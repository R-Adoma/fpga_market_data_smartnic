class ethernet_coverage extends uvm_subscriber #(axis_packet);

    `uvm_component_utils(ethernet_coverage)

    int unsigned frame_length;
    int unsigned max_gap;

    bit [15:0] ethertype;
    bit header_complete;

    bit ingress_error;
    bit user_error;
    bit keep_error;

    bit first_error;
    bit middle_error;
    bit last_error;

    // Inter-packet timing
    int unsigned packet_gap;
    bit packet_gap_valid;

    // Previous packet error state
    bit previous_ingress_error;
    bit previous_error_valid;

    bit [1:0] error_transition;

    // Backpressure measurements
    int unsigned max_stall;

    bit packet_stalled;
    bit last_stalled;


    covergroup eth_cg;

        option.per_instance = 1;

        // Ethernet header boundaries
        cp_length: coverpoint frame_length {

            bins partial_dst = {[1:5]};
            bins dst_complete = {6};

            bins partial_src = {[7:11]};
            bins src_complete = {12};

            bins partial_type = {13};
            bins header_only = {14};

            bins short_frame = {[15:63]};
            bins min_wire_size = {64};
            bins normal_frame = {[65:1513]};
            bins maximum_frame = {1514};

        }

        // Only classify complete Ethernet headers
        cp_ethertype: coverpoint ethertype
            iff (header_complete) {

            bins ipv4 = {16'h0800};
            bins ipv6 = {16'h86DD};
            bins arp = {16'h0806};

            bins vlan = {16'h8100};
            bins provider_vlan = {16'h88A8};

            // Explicit ranges because default bins are
            // excluded from coverage metrics
            bins other = {
                [16'h0000:16'h07FF],
                [16'h0801:16'h0805],
                [16'h0807:16'h80FF],
                [16'h8101:16'h86DC],
                [16'h86DE:16'h88A7],
                [16'h88A9:16'hFFFF]
            };

        }

        cp_header_complete: coverpoint header_complete {

            bins truncated = {0};
            bins complete = {1};

        }

        // Any ingress error
        cp_error: coverpoint ingress_error {

            bins clean = {0};
            bins corrupted = {1};

        }

        // Independently cover each error mechanism
        cp_user_error: coverpoint user_error {

            bins absent = {0};
            bins present = {1};

        }

        cp_keep_error: coverpoint keep_error {

            bins absent = {0};
            bins present = {1};

        }

        // Error position coverage
        cp_first_error: coverpoint first_error {

            bins absent = {0};
            bins present = {1};

        }

        cp_middle_error: coverpoint middle_error {

            bins absent = {0};
            bins present = {1};

        }

        cp_last_error: coverpoint last_error {

            bins absent = {0};
            bins present = {1};

        }

        // Idle cycles within a packet
        cp_gap: coverpoint max_gap {

            bins no_gap = {0};
            bins short_gap = {[1:2]};
            bins long_gap = {[3:5]};
            bins extended_gap = {[6:$]};

        }

        // Idle cycles between consecutive packets
        cp_packet_gap: coverpoint packet_gap
            iff (packet_gap_valid) {

            bins back_to_back = {0};
            bins short_gap = {[1:5]};
            bins extended_gap = {[6:$]};

        }

        // Error transitions between consecutive packets
        cp_error_transition: coverpoint error_transition
            iff (previous_error_valid && packet_gap_valid) {

            bins clean_to_clean = {2'b00};
            bins clean_to_error = {2'b01};
            bins error_to_clean = {2'b10};
            bins error_to_error = {2'b11};

        }

        // NEW: Whether a packet experienced backpressure
        cp_packet_stalled: coverpoint packet_stalled {

            bins unstalled = {0};
            bins stalled = {1};

        }

        // NEW: Duration of longest consecutive stall
        cp_max_stall: coverpoint max_stall {

            bins no_stall = {0};
            bins short_stall = {[1:2]};
            bins medium_stall = {[3:5]};
            bins extended_stall = {[6:$]};

        }

        // NEW: Whether the final beat was stalled
        cp_last_stalled: coverpoint last_stalled {

            bins unstalled = {0};
            bins stalled = {1};

        }

        // Exercise complete and truncated headers
        // with and without ingress errors
        cross_header_error: cross cp_header_complete,
                                  cp_error;

        // Exercise individual and combined error types
        cross_error_types: cross cp_user_error,
                                 cp_keep_error;

        // Exercise error transitions under different
        // inter-packet timing conditions
        cross_gap_transition: cross cp_packet_gap,
                                    cp_error_transition
            iff (previous_error_valid && packet_gap_valid);

    endgroup


    function new(string name, uvm_component parent);

        super.new(name, parent);

        eth_cg = new();

        previous_ingress_error = 0;
        previous_error_valid = 0;

    endfunction


    function void write(axis_packet t);

        frame_length = t.data.size();

        max_gap = t.observed_max_gap;

        header_complete = (frame_length >= 14);

        ethertype = '0;

        // Reset coverage sampling state for each packet
        ingress_error = 0;
        user_error = 0;
        keep_error = 0;

        first_error = 0;
        middle_error = 0;
        last_error = 0;


        // Extract EtherType when available
        if (header_complete) begin

            ethertype = {
                t.data[12],
                t.data[13]
            };

        end


        // Identify ingress error types and positions
        foreach (t.data[i]) begin

            // Independently detect TUSER errors
            if (t.user[i])
                user_error = 1;

            // Independently detect TKEEP errors
            if (!t.keep[i])
                keep_error = 1;

            // Identify the position of either error type
            if (t.user[i] || !t.keep[i]) begin

                if (i == 0)
                    first_error = 1;

                if (i == frame_length - 1)
                    last_error = 1;

                if (i > 0 && i < frame_length - 1)
                    middle_error = 1;

            end

        end

        // Aggregate error status for the entire frame
        ingress_error = user_error || keep_error;


        // Capture observed inter-packet timing
        packet_gap = t.observed_inter_packet_gap;
        packet_gap_valid = t.inter_packet_gap_valid;

        // Construct transition from previous to current packet
        error_transition = {
            previous_ingress_error,
            ingress_error
        };


        // NEW: Capture observed backpressure information
        max_stall = t.observed_max_stall;

        packet_stalled = (t.observed_stall_cycles > 0);

        last_stalled = t.observed_last_stall;


        // Sample before updating previous packet state
        eth_cg.sample();


        // Retain current error status for the next packet
        previous_ingress_error = ingress_error;
        previous_error_valid = 1'b1;

    endfunction


    function void report_phase(uvm_phase phase);

        super.report_phase(phase);

        `uvm_info("ETH_COV", $sformatf(
            "\n--- Ethernet Functional Coverage ---\n\
            Frame length:         %0.2f%%\n\
            EtherType:            %0.2f%%\n\
            Header completeness:  %0.2f%%\n\
            Ingress error:        %0.2f%%\n\
            TUSER error:          %0.2f%%\n\
            TKEEP error:          %0.2f%%\n\
            First byte error:     %0.2f%%\n\
            Middle byte error:    %0.2f%%\n\
            Last byte error:      %0.2f%%\n\
            Inter-byte gap:       %0.2f%%\n\
            Inter-packet gap:     %0.2f%%\n\
            Error transition:     %0.2f%%\n\
            Packet stalled:       %0.2f%%\n\
            Maximum stall:        %0.2f%%\n\
            Final beat stalled:   %0.2f%%\n\
            Header/Error cross:   %0.2f%%\n\
            Error type cross:     %0.2f%%\n\
            Gap/Transition cross: %0.2f%%\n\
            ------------------------------------\n\
            Overall coverage:     %0.2f%%",
            eth_cg.cp_length.get_inst_coverage(),
            eth_cg.cp_ethertype.get_inst_coverage(),
            eth_cg.cp_header_complete.get_inst_coverage(),
            eth_cg.cp_error.get_inst_coverage(),
            eth_cg.cp_user_error.get_inst_coverage(),
            eth_cg.cp_keep_error.get_inst_coverage(),
            eth_cg.cp_first_error.get_inst_coverage(),
            eth_cg.cp_middle_error.get_inst_coverage(),
            eth_cg.cp_last_error.get_inst_coverage(),
            eth_cg.cp_gap.get_inst_coverage(),
            eth_cg.cp_packet_gap.get_inst_coverage(),
            eth_cg.cp_error_transition.get_inst_coverage(),
            eth_cg.cp_packet_stalled.get_inst_coverage(),
            eth_cg.cp_max_stall.get_inst_coverage(),
            eth_cg.cp_last_stalled.get_inst_coverage(),
            eth_cg.cross_header_error.get_inst_coverage(),
            eth_cg.cross_error_types.get_inst_coverage(),
            eth_cg.cross_gap_transition.get_inst_coverage(),
            eth_cg.get_inst_coverage()
        ), UVM_LOW)

    endfunction

endclass
