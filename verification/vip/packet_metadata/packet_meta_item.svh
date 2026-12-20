class packet_meta_item extends uvm_sequence_item;
    `uvm_object_utils(packet_meta_item)

    packet_meta_t meta; 

    function new(string name = "packet_meta_item"); 
        super.new(name);
    endfunction

    
endclass
