class axis_driver extends uvm_driver #(axis_packet);

    `uvm_component_utils(axis_driver)

    virtual axis_if vif;


    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction


    function void build_phase(uvm_phase phase);

        super.build_phase(phase);

        if (!uvm_config_db#(virtual axis_if)::get(
            this, "", "vif", vif
        )) begin

            `uvm_fatal("NOVIF",
                $sformatf("Missing vif for %s",
                    get_full_name()))

        end

    endfunction


    task run_phase(uvm_phase phase);

        axis_packet pkt;
        bit completed;

        @(vif.drv_cb);

        drive_idle();

        forever begin

            // Do not begin a new transaction during reset
            while (vif.drv_cb.rst_n !== 1'b1) begin

                drive_idle();

                @(vif.drv_cb);

            end

            seq_item_port.get_next_item(pkt);

            // Reset could have occurred while waiting for an item
            while (vif.drv_cb.rst_n !== 1'b1) begin

                drive_idle();

                @(vif.drv_cb);

            end

            drive_packet(pkt, completed);

            if (completed) begin

                `uvm_info("DRV",
                    $sformatf(
                        "Sent packet: length=%0d",
                        pkt.length
                    ),
                    UVM_MEDIUM)

            end else begin

                `uvm_info("DRV",
                    $sformatf(
                        "Packet aborted by reset: length=%0d",
                        pkt.length
                    ),
                    UVM_MEDIUM)

            end

            seq_item_port.item_done();

        end

    endtask

    task drive_idle();

        vif.drv_cb.tdata  <= '0;
        vif.drv_cb.tvalid <= 1'b0;
        vif.drv_cb.tlast  <= 1'b0;
        vif.drv_cb.tkeep  <= 1'b0;
        vif.drv_cb.tuser  <= 1'b0;

    endtask


    task drive_packet(
        axis_packet pkt,
        output bit completed
    );

        completed = 1'b0;

        // Optional inter-packet delay
        if (pkt.inter_packet_delay > 0) begin

            vif.drv_cb.tvalid <= 1'b0;
            vif.drv_cb.tlast  <= 1'b0;

            repeat (pkt.inter_packet_delay) begin

                @(vif.drv_cb);

                if (vif.drv_cb.rst_n !== 1'b1) begin
                    drive_idle();
                    return;
                end

            end

        end


        foreach (pkt.data[i]) begin

            // Check reset before presenting a new beat
            if (vif.drv_cb.rst_n !== 1'b1) begin
                drive_idle();
                return;
            end

            vif.drv_cb.tdata  <= pkt.data[i];
            vif.drv_cb.tvalid <= 1'b1;
            vif.drv_cb.tlast  <=
                (i == pkt.data.size() - 1);

            vif.drv_cb.tkeep <= pkt.keep[i];
            vif.drv_cb.tuser <= pkt.user[i];


            // Wait for acceptance or reset
            do begin

                @(vif.drv_cb);

                if (vif.drv_cb.rst_n !== 1'b1) begin

                    drive_idle();
                    return;

                end

            end while (vif.drv_cb.tready !== 1'b1);


            // Optional inter-byte gap
            if (i < pkt.data.size() - 1 &&
                pkt.inter_byte_delay > 0) begin

                vif.drv_cb.tvalid <= 1'b0;

                repeat (pkt.inter_byte_delay) begin

                    @(vif.drv_cb);

                    if (vif.drv_cb.rst_n !== 1'b1) begin

                        drive_idle();
                        return;

                    end

                end

            end

        end

        drive_idle();

        completed = 1'b1;

    endtask

endclass