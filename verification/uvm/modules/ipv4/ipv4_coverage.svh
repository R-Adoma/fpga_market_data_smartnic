class ipv4_coverage extends uvm_subscriber #(axis_packet);

    `uvm_component_utils(ipv4_coverage)

    int unsigned frame_length;

    bit [15:0] ethertype;

    bit ethernet_complete;
    bit is_ipv4;

    bit version_ihl_present;
    bit protocol_present;

    bit [3:0] version;
    bit [3:0] ihl;

    bit is_udp;

    bit header_complete;

    bit user_error;
    bit keep_error;


    covergroup ipv4_cg;

        option.per_instance = 1;

        // Ethernet classification
        cp_classification: coverpoint is_ipv4
            iff (ethernet_complete) {

            bins non_ipv4 = {0};
            bins ipv4 = {1};

        }

        // IPv4-specific header boundaries
        cp_length: coverpoint frame_length
            iff (is_ipv4) {

            bins ethernet_only = {14};

            bins before_protocol = {[15:23]};
            bins protocol_present = {[24:26]};

            bins partial_src_ip = {[27:29]};
            bins complete_src_ip = {30};

            bins partial_dst_ip = {[31:33]};

            bins complete_header = {34};
            bins with_payload = {[35:$]};

        }

        // Version classification
        cp_version: coverpoint version
            iff (is_ipv4 && version_ihl_present) {

            bins supported = {4};

            bins unsupported = {
                [0:3],
                [5:15]
            };

        }

        // Header length classification
        cp_ihl: coverpoint ihl
            iff (is_ipv4 && version_ihl_present) {

            bins supported = {5};

            bins too_short = {[0:4]};
            bins options = {[6:15]};

        }

        // Protocol classification
        cp_protocol: coverpoint is_udp
            iff (is_ipv4 && protocol_present) {

            bins non_udp = {0};
            bins udp = {1};

        }

        // IPv4 header completeness
        cp_header_complete: coverpoint header_complete
            iff (is_ipv4) {

            bins truncated = {0};
            bins complete = {1};

        }

        // Ingress error mechanisms
        cp_user_error: coverpoint user_error {

            bins absent = {0};
            bins present = {1};

        }

        cp_keep_error: coverpoint keep_error {

            bins absent = {0};
            bins present = {1};

        }

        // Exercise different combinations of
        // supported and unsupported header fields
        cross_version_ihl: cross cp_version, cp_ihl;

        // Exercise each ingress error combination
        cross_error_types: cross cp_user_error,
                                 cp_keep_error;

    endgroup


    function new(string name, uvm_component parent);

        super.new(name, parent);

        ipv4_cg = new();

    endfunction


    function void write(axis_packet t);

        frame_length = t.data.size();

        ethernet_complete = (frame_length >= 14);

        ethertype = '0;
        is_ipv4 = 0;

        version = '0;
        ihl = '0;

        is_udp = 0;

        version_ihl_present = 0;
        protocol_present = 0;
        header_complete = 0;

        user_error = 0;
        keep_error = 0;


        // Determine Ethernet classification
        if (ethernet_complete) begin

            ethertype = {t.data[12], t.data[13]};

            is_ipv4 = (ethertype == 16'h0800);

        end


        // Interpret IPv4 fields only for IPv4 frames
        if (is_ipv4) begin

            version_ihl_present = (frame_length >= 15);

            protocol_present = (frame_length >= 24);

            header_complete = (frame_length >= 34);

            if (version_ihl_present) begin

                version = t.data[14][7:4];
                ihl = t.data[14][3:0];

            end

            if (protocol_present)
                is_udp = (t.data[23] == 8'h11);

        end


        // Find ingress errors
        foreach (t.data[i]) begin

            if (t.user[i])
                user_error = 1;

            if (!t.keep[i])
                keep_error = 1;

        end


        ipv4_cg.sample();

    endfunction


    function void report_phase(uvm_phase phase);

        super.report_phase(phase);

        `uvm_info("IPV4_COV", $sformatf(
            "\n--- IPv4 Functional Coverage ---\n\
            Classification:       %0.2f%%\n\
            Header boundaries:    %0.2f%%\n\
            Version:              %0.2f%%\n\
            IHL:                  %0.2f%%\n\
            Protocol:             %0.2f%%\n\
            Header completeness:  %0.2f%%\n\
            TUSER error:          %0.2f%%\n\
            TKEEP error:          %0.2f%%\n\
            Version/IHL cross:    %0.2f%%\n\
            Error type cross:     %0.2f%%\n\
            --------------------------------\n\
            Overall:              %0.2f%%",
            ipv4_cg.cp_classification.get_inst_coverage(),
            ipv4_cg.cp_length.get_inst_coverage(),
            ipv4_cg.cp_version.get_inst_coverage(),
            ipv4_cg.cp_ihl.get_inst_coverage(),
            ipv4_cg.cp_protocol.get_inst_coverage(),
            ipv4_cg.cp_header_complete.get_inst_coverage(),
            ipv4_cg.cp_user_error.get_inst_coverage(),
            ipv4_cg.cp_keep_error.get_inst_coverage(),
            ipv4_cg.cross_version_ihl.get_inst_coverage(),
            ipv4_cg.cross_error_types.get_inst_coverage(),
            ipv4_cg.get_inst_coverage()
        ), UVM_LOW)

    endfunction

endclass