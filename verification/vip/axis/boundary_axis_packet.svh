class boundary_axis_packet extends axis_packet;
    `uvm_object_utils(boundary_axis_packet)

    function new(string name = "boundary_axis_packet");
        super.new(name);
    endfunction

    constraint boundary_pkt_constr {
        length dist {1 := 50, 1500 := 50};
    }
endclass
