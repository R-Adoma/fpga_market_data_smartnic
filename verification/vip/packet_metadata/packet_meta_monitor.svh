class packet_meta_monitor extends uvm_monitor;

    `uvm_component_utils(packet_meta_monitor)

    virtual packet_meta_if vif;

    uvm_analysis_port #(packet_meta_item) ap;


    function new(string name, uvm_component parent);

        super.new(name, parent);

        ap = new("ap", this);

    endfunction

    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        if(!uvm_config_db#(virtual packet_meta_if)::get(
            this, "", "vif", vif
        )) begin
                `uvm_fatal("NOVIF",
                "Metadata virtual interface not configured") 
        end

    endfunction

    task run_phase(uvm_phase phase);

        packet_meta_item pkt;

        forever begin

            @(vif.mon_cb);

            if (vif.mon_cb.rst === 1'b0) begin

                if (vif.mon_cb.meta.meta_valid === 1'b1) begin

                    // Allocate an independent observed transaction
                    pkt = packet_meta_item::type_id::create(
                        "observed_meta"
                    );

                    // Capture the complete metadata struct
                    pkt.meta = vif.mon_cb.meta;

                    `uvm_info("META_MON",
                        $sformatf(
                            "Observed: dst=%012h src=%012h type=%04h len=%0d error=%b",
                            pkt.meta.meta_dst_mac,
                            pkt.meta.meta_src_mac,
                            pkt.meta.meta_eth_type,
                            pkt.meta.meta_frame_length,
                            pkt.meta.meta_parse_error
                        ),
                        UVM_MEDIUM)

                    // Publish the observed metadata
                    ap.write(pkt);

                end

            end

        end

    endtask

endclass