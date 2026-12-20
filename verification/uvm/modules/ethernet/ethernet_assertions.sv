module ethernet_assertions (
    input logic clk,
    input logic rst_n,

    input logic tvalid,
    input logic tready,
    input logic tlast,

    input logic meta_valid
);

    logic accepted_eof;

    assign accepted_eof = tvalid && tready && tlast;


    // Every accepted EOF must produce metadata
    property p_eof_generates_metadata;

        @(posedge clk)
        disable iff (!rst_n)

        accepted_eof |=> meta_valid;

    endproperty

    a_eof_generates_metadata:
        assert property (p_eof_generates_metadata)
        else $error(
            "ETH: Accepted EOF did not generate metadata"
        );


    // No metadata without an accepted EOF
    property p_no_spurious_metadata;

        @(posedge clk)
        disable iff (!rst_n)

        !accepted_eof |=> !meta_valid;

    endproperty

    a_no_spurious_metadata:
        assert property (p_no_spurious_metadata)
        else $error(
            "ETH: Metadata generated without accepted EOF"
        );


    // Metadata validity must be cleared by reset
    property p_reset_clears_metadata;

        @(posedge clk)

        !rst_n |=> !meta_valid;

    endproperty

    a_reset_clears_metadata:
        assert property (p_reset_clears_metadata)
        else $error(
            "ETH: Metadata validity not cleared by reset"
        );


    // Exercise successful EOF reception
    c_accepted_eof:
        cover property (
            @(posedge clk)
            disable iff (!rst_n)
            accepted_eof
        );


    // Exercise EOF under backpressure
    c_stalled_eof:
        cover property (
            @(posedge clk)
            disable iff (!rst_n)
            tvalid && !tready && tlast
        );


    // Exercise consecutive EOF transfers
    c_consecutive_eof:
        cover property (
            @(posedge clk)
            disable iff (!rst_n)
            accepted_eof ##1 accepted_eof
        );

endmodule
