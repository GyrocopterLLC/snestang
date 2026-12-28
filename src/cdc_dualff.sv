module cdc_dualff
(
    input  logic rstn_i,
    input  logic sig_src_i,
    input  logic clk_dest_i,
    output logic sig_dest_o
);

logic dest_cdc_1;

always_ff @(posedge clk_dest_i or negedge rstn_i) begin
    if(!rstn_i) begin
        dest_cdc_1 <= '0;
        sig_dest_o <= '0;
    end else begin
        dest_cdc_1 <= sig_src_i;
        sig_dest_o <= dest_cdc_1;
    end
end

endmodule
