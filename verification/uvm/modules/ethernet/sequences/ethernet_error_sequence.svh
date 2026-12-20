class ethernet_error_sequence
    extends uvm_sequence #(axis_packet);

    `uvm_object_utils(ethernet_error_sequence)

    int unsigned lengths[] = '{
        1, 6, 13, 14, 64, 1514
    };

    // TUSER and TKEEP error types
    typedef enum {
        USER_ERROR,
        KEEP_ERROR,
        COMBINED_ERROR
    } error_type_t;

    // Possible error positions
    typedef enum {
        FIRST_BEAT,
        MIDDLE_BEAT,
        LAST_BEAT
    } error_position_t;


    function new(string name = "ethernet_error_sequence");
        super.new(name);
    endfunction


    function int unsigned get_num_packets();

        return lengths.size() * 3 * 3;

    endfunction


    task body();

        ethernet_frame frame;

        axis_packet full_pkt;
        axis_packet pkt;

        int unsigned error_idx;

        error_type_t error_type;
        error_position_t error_position;


        foreach (lengths[i]) begin

            for (int e = 0; e < 3; e++) begin

                for (int p = 0; p < 3; p++) begin

                    error_type = error_type_t'(e);
                    error_position = error_position_t'(p);

                    // Generate a complete Ethernet frame
                    frame = ethernet_frame::type_id::create(
                        "frame"
                    );

                    if (!frame.randomize() with {
                        payload.size() == 1500;
                    })
                        `uvm_fatal("ETH_ERR",
                            "Frame randomisation failed")

                    full_pkt = frame.serialize();


                    // Construct packet of desired length
                    pkt = axis_packet::type_id::create(
                        "error_pkt"
                    );

                    pkt.length = lengths[i];

                    pkt.data = new[pkt.length];
                    pkt.keep = new[pkt.length];
                    pkt.user = new[pkt.length];

                    pkt.inter_byte_delay = 0;


                    // Initially construct a clean packet
                    foreach (pkt.data[j]) begin

                        pkt.data[j] = full_pkt.data[j];
                        pkt.keep[j] = 1'b1;
                        pkt.user[j] = 1'b0;

                    end


                    // Select error injection position
                    case (error_position)

                        FIRST_BEAT:
                            error_idx = 0;

                        MIDDLE_BEAT:
                            error_idx = pkt.length / 2;

                        LAST_BEAT:
                            error_idx = pkt.length - 1;

                    endcase


                    // Inject the selected error
                    case (error_type)

                        USER_ERROR:
                            pkt.user[error_idx] = 1'b1;

                        KEEP_ERROR:
                            pkt.keep[error_idx] = 1'b0;
                        COMBINED_ERROR: begin
                            pkt.user[error_idx] = 1'b1;
                            pkt.keep[error_idx] = 1'b0;
                        end
                    endcase


                    start_item(pkt);
                    finish_item(pkt);


                    `uvm_info("ETH_ERR",
                        $sformatf(
                            "Sent: length=%0d type=%s position=%s index=%0d",
                            pkt.length,
                            error_type.name(),
                            error_position.name(),
                            error_idx
                        ),
                        UVM_MEDIUM)

                end

            end

        end

    endtask

endclass
