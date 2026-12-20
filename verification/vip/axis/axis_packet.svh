class axis_packet extends uvm_sequence_item;
    `uvm_object_utils(axis_packet)

    rand int unsigned length;
    rand logic [7:0] data[];
    rand int unsigned inter_byte_delay;
    int unsigned observed_max_gap;

    rand bit keep[];
    rand bit user[];

    logic [31:0] ingress_ts;

    // Requested idle cycles before transmitting this packet
    int unsigned inter_packet_delay = 0;

    // Observed idle cycles between this and the previous packet
    int unsigned observed_inter_packet_gap;

    // Whether a previous completed packet exists
    bit inter_packet_gap_valid;

    // Total stalled cycles during this packet
    int unsigned observed_stall_cycles;

    // Longest consecutive stall
    int unsigned observed_max_stall;

    // Whether the final beat experienced backpressure
    bit observed_last_stall;


    constraint packet_constraints {
        length inside {[1:1514]};
        data.size() == length;
        inter_byte_delay dist {0 := 70, [1:5] :/ 30};
    }

    constraint sideband_sizes {
        keep.size() == length;
        user.size() == length;
    }

    constraint default_sidebands {
        foreach (keep[i])
            soft keep[i] == 1'b1; // soft so defaults not hard required

        foreach (user[i])
            soft user[i] == 1'b0;
    }

    function new(string name = "axis_packet");
        super.new(name);
    endfunction
endclass
