class axis_monitor extends uvm_monitor;

    `uvm_component_utils(axis_monitor)

    uvm_analysis_port #(axis_packet) ap;

    virtual axis_if vif;


    function new(string name, uvm_component parent);

        super.new(name, parent);
        ap = new("ap", this);

    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "vif", vif
        )) begin

            `uvm_fatal("NOVIF",
                $sformatf("Missing vif for %s", get_full_name()))

        end

    endfunction


    task run_phase(uvm_phase phase);

        logic [31:0] first_beat_ts;

        logic [7:0] packet_bytes[$];
        bit packet_keep[$];
        bit packet_user[$];

        axis_packet pkt;

        // Inter-byte gap measurements
        int unsigned gap_run, max_gap;

        // Inter-packet gap measurements
        int unsigned inter_packet_gap;
        int unsigned captured_packet_gap;

        bit previous_packet_seen;
        bit captured_gap_valid;

        // Backpressure measurements
        int unsigned stall_cycles;
        int unsigned stall_run;
        int unsigned max_stall;

        bit last_stall;


        forever begin

            @(vif.mon_cb);

            if (vif.mon_cb.rst_n !== 1'b1) begin

                packet_bytes.delete();
                packet_keep.delete();
                packet_user.delete();

                gap_run = 0;
                max_gap = 0;

                first_beat_ts = '0;

                inter_packet_gap = 0;
                captured_packet_gap = 0;

                previous_packet_seen = 0;
                captured_gap_valid = 0;

                // Reset backpressure measurements
                stall_cycles = 0;
                stall_run = 0;
                max_stall = 0;

                last_stall = 0;

            end else if (vif.mon_cb.tvalid === 1'b1 &&
                         vif.mon_cb.tready === 1'b1) begin

                // Successful transfer terminates both
                // idle and stall runs
                gap_run = 0;
                stall_run = 0;


                // Capture first-beat observation information
                if (packet_bytes.size() == 0) begin

                    first_beat_ts = vif.mon_cb.current_ts;

                    captured_packet_gap = inter_packet_gap;
                    captured_gap_valid = previous_packet_seen;

                    inter_packet_gap = 0;

                end


                packet_bytes.push_back(vif.mon_cb.tdata);
                packet_keep.push_back(vif.mon_cb.tkeep);
                packet_user.push_back(vif.mon_cb.tuser);


                if (vif.mon_cb.tlast === 1'b1) begin

                    pkt = axis_packet::type_id::create(
                        "captured_pkt"
                    );

                    pkt.length = packet_bytes.size();

                    pkt.data = packet_bytes;
                    pkt.keep = packet_keep;
                    pkt.user = packet_user;

                    pkt.observed_max_gap = max_gap;
                    pkt.ingress_ts = first_beat_ts;

                    // Store observed inter-packet timing
                    pkt.observed_inter_packet_gap =
                        captured_packet_gap;

                    pkt.inter_packet_gap_valid =
                        captured_gap_valid;

                    // Store observed backpressure
                    pkt.observed_stall_cycles =
                        stall_cycles;

                    pkt.observed_max_stall =
                        max_stall;

                    pkt.observed_last_stall =
                        last_stall;


                    packet_bytes.delete();
                    packet_keep.delete();
                    packet_user.delete();

                    max_gap = 0;

                    // Begin measuring the next packet gap
                    previous_packet_seen = 1'b1;
                    inter_packet_gap = 0;

                    // Reset backpressure measurements
                    // for the next packet
                    stall_cycles = 0;
                    stall_run = 0;
                    max_stall = 0;

                    last_stall = 0;


                    ap.write(pkt);

                    `uvm_info("MON",
                        $sformatf(
                            "Received packet: length=%0d max_gap=%0d packet_gap=%0d gap_valid=%b stall_cycles=%0d max_stall=%0d last_stall=%b",
                            pkt.length,
                            pkt.observed_max_gap,
                            pkt.observed_inter_packet_gap,
                            pkt.inter_packet_gap_valid,
                            pkt.observed_stall_cycles,
                            pkt.observed_max_stall,
                            pkt.observed_last_stall
                        ),
                        UVM_MEDIUM)

                end

            end else if (vif.mon_cb.tvalid === 1'b1 &&
                         vif.mon_cb.tready === 1'b0) begin

                // Valid beat presented but not accepted
                stall_cycles++;
                stall_run++;

                if (stall_run > max_stall)
                    max_stall = stall_run;

                // Sticky flag indicating that the final
                // beat experienced backpressure
                if (vif.mon_cb.tlast === 1'b1)
                    last_stall = 1'b1;

                // Backpressure is not a source idle gap
                gap_run = 0;

            end else if (packet_bytes.size() != 0 &&
                         vif.mon_cb.tvalid === 1'b0) begin

                // Measure idle cycles within a packet
                gap_run++;

                if (gap_run > max_gap)
                    max_gap = gap_run;

                stall_run = 0;

            end else if (packet_bytes.size() == 0 &&
                         previous_packet_seen &&
                         vif.mon_cb.tvalid === 1'b0) begin

                // Measure idle cycles between packets
                inter_packet_gap++;

                gap_run = 0;
                stall_run = 0;

            end else begin

                gap_run = 0;
                stall_run = 0;

            end

        end

    endtask

endclass