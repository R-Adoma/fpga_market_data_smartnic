"""Reusable cocotb components for the project's 8-bit AXI-stream interfaces."""

from __future__ import annotations

import random
from collections.abc import Callable
from dataclasses import dataclass

import cocotb
from cocotb.queue import Queue
from cocotb.triggers import ReadOnly, RisingEdge

from .transactions import AxisFrame


@dataclass(frozen=True)
class AxisByteBus:
    """Handles belonging to one 8-bit AXI-stream-style interface."""

    data: object
    keep: object
    valid: object
    ready: object
    last: object
    user: object

    @classmethod
    def from_prefix(cls, dut, prefix: str) -> "AxisByteBus":
        return cls(
            data=getattr(dut, f"{prefix}_tdata"),
            keep=getattr(dut, f"{prefix}_tkeep"),
            valid=getattr(dut, f"{prefix}_tvalid"),
            ready=getattr(dut, f"{prefix}_tready"),
            last=getattr(dut, f"{prefix}_tlast"),
            user=getattr(dut, f"{prefix}_tuser"),
        )


@dataclass(frozen=True)
class ObservedAxisFrame:
    """A frame reconstructed only from accepted interface transfers."""

    frame: AxisFrame
    first_cycle: int
    last_cycle: int

    @property
    def transfer_cycles(self) -> int:
        return self.last_cycle - self.first_cycle + 1


GapPolicy = Callable[[int], int]
ReadyPolicy = Callable[[int], bool]


class AxisByteDriver:
    """Active source driver accepting complete ``AxisFrame`` transactions."""

    def __init__(self, bus: AxisByteBus, clock, *, rng: random.Random | None = None):
        self.bus = bus
        self.clock = clock
        self.rng = rng if rng is not None else random.Random(0)
        self._drive_idle()

    def _drive_idle(self) -> None:
        self.bus.data.value = 0
        self.bus.keep.value = 1
        self.bus.valid.value = 0
        self.bus.last.value = 0
        self.bus.user.value = 0

    async def send(
        self,
        frame: AxisFrame,
        *,
        gap_cycles: int = 0,
        gap_policy: GapPolicy | None = None,
    ) -> None:
        """Drive one frame, holding each beat until an accepted handshake.

        ``gap_policy(byte_index)`` returns the number of idle cycles inserted
        before that byte. A fixed ``gap_cycles`` is convenient for directed
        tests; a seeded policy can provide reproducible random gaps.
        """

        if not isinstance(frame, AxisFrame):
            raise TypeError("AxisByteDriver.send expects an AxisFrame")
        if gap_cycles < 0:
            raise ValueError("gap_cycles cannot be negative")

        for index, byte in enumerate(frame.data):
            gaps = gap_policy(index) if gap_policy is not None else gap_cycles
            if not isinstance(gaps, int) or isinstance(gaps, bool) or gaps < 0:
                raise ValueError("gap policy must return a non-negative integer")
            if gaps:
                self.bus.valid.value = 0
                self.bus.last.value = 0
                self.bus.user.value = 0
                for _ in range(gaps):
                    await RisingEdge(self.clock)

            self.bus.data.value = byte
            self.bus.keep.value = 1
            self.bus.valid.value = 1
            self.bus.last.value = int(index == len(frame.data) - 1)
            self.bus.user.value = int(frame.user_error)

            while True:
                await RisingEdge(self.clock)
                if int(self.bus.ready.value):
                    break

        self._drive_idle()

    def random_gap_policy(self, *, probability: float, maximum: int = 1) -> GapPolicy:
        """Create a reproducible per-byte gap policy using this driver's RNG."""

        if not 0.0 <= probability <= 1.0:
            raise ValueError("probability must be between zero and one")
        if maximum < 1:
            raise ValueError("maximum must be at least one")

        def policy(_index: int) -> int:
            return self.rng.randint(1, maximum) if self.rng.random() < probability else 0

        return policy


class AxisByteMonitor:
    """Passive monitor and basic protocol checker.

    The monitor has no connection to the driver. It reconstructs frames solely
    from ``valid && ready`` transfers observed on the bus.
    """

    def __init__(self, bus: AxisByteBus, clock, *, reset=None, name: str = "axis"):
        self.bus = bus
        self.clock = clock
        self.reset = reset
        self.name = name
        self.frames: Queue[ObservedAxisFrame] = Queue()
        self.cycle = 0
        self._task = None
        self._partial = bytearray()
        self._frame_error = False
        self._first_cycle = 0
        self._stalled_values: tuple[int, int, int, int] | None = None

    def start(self):
        if self._task is None:
            self._task = cocotb.start_soon(self._run())
        return self._task

    async def get(self) -> ObservedAxisFrame:
        return await self.frames.get()

    async def _run(self) -> None:
        while True:
            await RisingEdge(self.clock)
            await ReadOnly()
            self.cycle += 1

            if self.reset is not None and int(self.reset.value):
                self._partial.clear()
                self._frame_error = False
                self._stalled_values = None
                continue

            valid = int(self.bus.valid.value)
            ready = int(self.bus.ready.value)
            values = (
                int(self.bus.data.value),
                int(self.bus.keep.value),
                int(self.bus.last.value),
                int(self.bus.user.value),
            )

            if self._stalled_values is not None:
                if not valid:
                    raise AssertionError(f"{self.name}: valid dropped while stalled at cycle {self.cycle}")
                if values != self._stalled_values:
                    raise AssertionError(
                        f"{self.name}: payload/sideband changed while stalled at cycle {self.cycle}; "
                        f"previous={self._stalled_values}, current={values}"
                    )

            self._stalled_values = values if valid and not ready else None

            if not (valid and ready):
                continue

            data, keep, last, user = values
            if not self._partial:
                self._first_cycle = self.cycle
            if not keep:
                self._frame_error = True
            self._partial.append(data)
            self._frame_error |= bool(user)

            if last:
                observed = ObservedAxisFrame(
                    frame=AxisFrame(data=bytes(self._partial), user_error=self._frame_error),
                    first_cycle=self._first_cycle,
                    last_cycle=self.cycle,
                )
                await self.frames.put(observed)
                self._partial.clear()
                self._frame_error = False


class AxisReadyDriver:
    """Active sink-side ready generator, independent of the passive monitor."""

    def __init__(self, ready_signal, clock, *, reset=None, rng: random.Random | None = None):
        self.ready = ready_signal
        self.clock = clock
        self.reset = reset
        self.rng = rng if rng is not None else random.Random(0)
        self._task = None

    def start(self, policy: ReadyPolicy | None = None):
        if self._task is not None:
            raise RuntimeError("AxisReadyDriver is already running")
        selected = policy if policy is not None else (lambda _cycle: True)
        self._task = cocotb.start_soon(self._run(selected))
        return self._task

    async def _run(self, policy: ReadyPolicy) -> None:
        cycle = 0
        self.ready.value = 0
        while True:
            if self.reset is not None and int(self.reset.value):
                self.ready.value = 0
            else:
                self.ready.value = int(bool(policy(cycle)))
            await RisingEdge(self.clock)
            cycle += 1

    @staticmethod
    def pattern(values: tuple[bool, ...]) -> ReadyPolicy:
        if not values:
            raise ValueError("ready pattern cannot be empty")
        return lambda cycle: values[cycle % len(values)]

    def random_policy(self, *, stall_probability: float) -> ReadyPolicy:
        if not 0.0 <= stall_probability <= 1.0:
            raise ValueError("stall_probability must be between zero and one")
        return lambda _cycle: self.rng.random() >= stall_probability


__all__ = [
    "AxisByteBus",
    "ObservedAxisFrame",
    "AxisByteDriver",
    "AxisByteMonitor",
    "AxisReadyDriver",
]
