
import spc700::*;

module MulDiv(
    input CLK,
    input RST_N,
    input EN,
    input SpcALUCtrl_r CTRL,
    input [7:0] A,
    input [7:0] X,
    input [7:0] Y,
    output [15:0] RES,
    output ZO,
    output VO,
    output HO,
    output SO
);

reg [15:0] tResult;
reg tV, tZ, tS;
reg [15:0] mulRes, mulTemp;
reg [15:0] mulA;
reg [7:0] mulY;
// DIV YA,X uses the SPC700's own 9-step algorithm on a 17-bit register, so that
// overflow (quotient > 255) gives the same A, Y and V as real hardware:
//   repeat 9 times: rotate left (17 bits); if v >= X<<9, flip bit 0; if bit 0, v -= X<<9
//   then A = v[7:0], Y = v[16:9], V = v[8]
// Checked against the hardware results for all 2^24 YA,X inputs.
// The microcode runs 9 steps before A/Y/flags are loaded.
reg [16:0] divv;
reg [16:0] divNext;
always @* begin : div_step
    reg [16:0] v;
    v = {divv[15:0], divv[16]};
    if (v >= {X, 9'b0}) v[0] = ~v[0];
    if (v[0]) v = v - {X, 9'b0};
    divNext = v;
end

always @(posedge CLK) begin
    if(RST_N == 1'b0) begin
      mulA <= {16{1'b0}};
      mulY <= {8{1'b0}};
      mulRes <= {16{1'b0}};
      divv <= {17{1'b0}};
    end else begin
      if(EN == 1'b1) begin
        if(CTRL.secOp == 4'b1110) begin
          mulRes <= mulTemp;
          mulA <= {mulA[14:0],1'b0};
          mulY <= {1'b0,mulY[7:1]};
        end
        else if(CTRL.secOp == 4'b1111) begin
          divv <= divNext;
        end
        else begin
          mulA <= {8'b00000000,A};
          mulY <= Y;
          mulRes <= {16{1'b0}};
          divv <= {1'b0,Y,A};
        end
      end
    end
end

always @* begin
    mulTemp = {16{1'b0}};
    if(CTRL.secOp == 4'b1110) begin
      if(mulY[0] == 1'b1) begin
        mulTemp = mulRes + mulA;
      end
      else begin
        mulTemp = mulRes;
      end
      tResult = mulTemp;
      if(mulTemp[15:8] == 0) begin
        tZ = 1'b1;
      end
      else begin
        tZ = 1'b0;
      end
      tV = 1'b0;
      tS = mulTemp[15];
    end
    else if(CTRL.secOp == 4'b1111) begin
      tResult = {divv[16:9],divv[7:0]};
      if(divv[7:0] == 0) begin
        tZ = 1'b1;
      end
      else begin
        tZ = 1'b0;
      end
      tV = divv[8];
      tS = divv[7];
    end
    else begin
      tResult = {16{1'b0}};
      tZ = 1'b0;
      tV = 1'b0;
      tS = 1'b0;
    end
end

assign RES = tResult;
assign ZO = tZ;
assign VO = tV;
assign SO = tS;
assign HO = Y[3:0] >= X[3:0] ? 1'b1 : 1'b0;

endmodule
