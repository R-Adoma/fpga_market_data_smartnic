class ethernet_frame extends uvm_object;

    `uvm_object_utils(ethernet_frame)

    rand bit [47:0] dst_mac;
    rand bit [47:0] src_mac;
    rand bit [15:0] ethertype;

    rand byte unsigned payload[];

    function new(string name = "ethernet_frame");
        super.new(name);
    endfunction

    // Constraints
    constraint c_ethertype {
        soft ethertype dist {
            16'h0800             := 50, //Ipv4
            16'h86DD             := 10, //Ipv6
            16'h0806             := 10, //arp
            16'h8100             := 10, //vlan
            16'h88A8             := 10, //prov. vlan
            [16'h0600:16'hFFFF]  :/ 10 //other
        };
    }

    constraint c_payload {
        payload.size() inside {[0:1500]};
    }

    // Serialization method
    function axis_packet serialize();
        axis_packet pkt; 

        pkt = axis_packet::type_id::create("serialized_pkt");
         // Determine length
        pkt.length = 14 + payload.size();
        // Allocate Arrays
        pkt.data = new[pkt.length];
        pkt.keep = new[pkt.length];
        pkt.user = new[pkt.length];
        // Serialize dest MAC
        for(int i = 0; i < 6; i++) begin 
            pkt.data[i] = dst_mac[47 - i*8 -: 8];
        end
        // Serialize source MAC
        for(int i = 0; i < 6; i++) begin 
            pkt.data[i+6] = src_mac[47 - i*8 -: 8];
        end
        // Serialize EtherType
        for(int i = 0; i < 2; i++) begin 
            pkt.data[i+12] = ethertype[15 - i*8 -: 8];
        end
        // Copy payload
        foreach (payload[i]) begin 
            pkt.data[i+14] = payload[i];
        end
        // Initialise sidebands and delay
        foreach (pkt.keep[i]) pkt.keep[i] = 1'b1;

        foreach (pkt.user[i]) pkt.user[i] = 1'b0;

        pkt.inter_byte_delay = 0;

        return pkt;
    endfunction

endclass