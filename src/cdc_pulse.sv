module cdc_pulse
(
    input  logic rstn_i,
    input  logic clk_src_i,
    input  logic clk_dest_i,
    input  logic pulse_src_i,
    output logic pulse_dest_o
);

logic       src_toggle;
logic [2:0] dest_toggle;


always_ff @(posedge clk_src_i or negedge rstn_i) begin
    if(!rstn_i) begin
        src_toggle <= 0;
    end else begin
        if(pulse_src_i) 
            src_toggle <= ~src_toggle;
    end
end

always_ff @(posedge clk_dest_i or negedge rstn_i) begin
    if(!rstn_i) begin
        dest_toggle <= 3'b000;
    end else begin
        dest_toggle <= {dest_toggle[1:0], src_toggle};
    end
end

assign pulse_dest_o = dest_toggle[2] ^ dest_toggle[1];

endmodule
