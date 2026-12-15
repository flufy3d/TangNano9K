`timescale 1ns/1ps
module tb_mul18;
 reg clk=0; always #5 clk=~clk; reg rst=1,start=0; wire busy,done; reg signed [17:0] a=0,b=0; wire signed [35:0] p;
 vista_mul18 u(.clk(clk),.rst(rst),.start(start),.busy(busy),.a(a),.b(b),.p(p),.done(done));
 reg [71:0] vec[0:399]; integer i,e=0;
 initial begin
  $readmemh("sim/mul_vecs.mem",vec);
  repeat(3) @(posedge clk); rst<=0; @(posedge clk);
  for(i=0;i<400;i=i+1) begin
   @(negedge clk); a<=vec[i][71:54]; b<=vec[i][53:36]; start<=1;
   @(posedge clk); @(negedge clk); start<=0;
   while(!done) @(posedge clk);
   if(p!==vec[i][35:0]) begin if(e<8) $display("ERR %0d a=%0d b=%0d got %0d exp %0d",i,$signed(a),$signed(b),p,$signed(vec[i][35:0])); e=e+1; end
   @(posedge clk);
  end
  if(e==0) $display("MUL TEST PASS"); else $display("MUL TEST FAIL %0d",e);
  $finish;
 end
endmodule
