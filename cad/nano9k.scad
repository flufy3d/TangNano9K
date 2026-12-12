/*
 Tang Nano 9K / 121 x 76 LCD  |  millimetres, OpenSCAD 2021.01
 Rear view: panel lower left is (0,0), HDMI left, FPC up.
 Z=0 is the outside of the bezel. Only assembly shows reference parts.
*/
part = "assembly"; // [assembly,exploded,plate,frame,rails,hdmi,usb,usb_gpio,fit,clip,trial,checks]
lcd_w = 121;
lcd_h = 76;
lcd_t = 3;
rim = 1.6;
lcd_gap = 0.4; // X clearance per side
y_wall_gap = 0.20; // rigid sidewall clearance per edge
pad_preload = 0.10; // [0:0.025:0.15]
pcb_x = 13.5;
pcb_y = 18; // [14:0.5:20]
standoff = 10.2;
slot_gap = 0.20; // per side, beam in socket
arm_angle = 2.5; // [1.5:0.25:3.0]
snap_engagement = 2.20; // [1.2:0.05:2.2]
end_gap = 0.22;  // PCB end to jaw
pcb_slot = 1.90;
foot_above_pcb = 11.4; // 11.4 with HDMI plug, 6.8 compact
show_headers = false;
show_plugs = false;
side_exit = false; // optional USB beam, for right-angle headers

/* [Hidden] */
$fn=40;

W=lcd_w; H=lcd_h;
face=1.4; back=face+lcd_t;
floor_z=back+.4;
base=back+standoff; top=base+1.6;
foot=top+foot_above_pcb;
bw=5.6; outside=2; wall=lcd_gap+2.2;
hdmi_out=1.65;
ax=pcb_x-hdmi_out+bw/2;
bx=pcb_x+70+outside-bw/2;
socket=bw+2*slot_gap;
outer=7.0; throat=4.4;
guard=6.2; // preserve the ribbon guard, independent of socket wall thickness
frame_h=floor_z+.6;
rest_span=H-2*pad_preload;
assert(y_wall_gap>=.15 && y_wall_gap<=.35 && pad_preload>=0 && pad_preload<=.15);
assert(rim>=1.4 && wall>=2.55 && lcd_t>=2.4);
echo("LCD Y: relaxed pad span / rigid wall span",rest_span,H+2*y_wall_gap);
winHi=floor_z+3.2;
f0=ax+socket/2+2; f1=bx-socket/2-2;
// q points outwards at either end of a rail. The socket pitch and throat match v1 and v2.
shoulder=winHi-.16;
arm_root=4.15;
arm_length=foot-3.6-shoulder;
free_q=arm_root+arm_length*tan(arm_angle);
hook_reach=free_q+snap_engagement;
assert(arm_angle>=1.5 && arm_angle<=3 && free_q>throat);
assert(snap_engagement>=1.2 && snap_engagement<=2.2 && slot_gap<=.45);
assert(throat+snap_engagement<=outer-.30 && free_q-.74<throat,"Check latch entry");
assert(arm_q("passing")-1.18>.75,"Check compressed hook clearance");
assert(ax-socket/2-1.8>9.4,"Move the left socket away from the screen spring");
assert(pcb_y>=11 && H-pcb_y-26>=26 && W>bx+10);
assert(foot_above_pcb>=6.8 && pcb_slot>=1.6 && end_gap>0);
assert(standoff>=8 && lcd_gap>0 && rim>lcd_gap && slot_gap>0);
module box(x,y,z,a,b,c) {translate([x,y,z]) cube([a,b,c]);}
module rr(x,y,w,h,r) {
 translate([x+r,y+r]) offset(r=r) square([w-2*r,h-2*r]);
}
// Extrude a Y-Z cross section along the X axis.
module yz(points,d=bw) {
 multmatrix([[0,0,1,0],[1,0,0,0],[0,1,0,0],[0,0,0,1]])
 linear_extrude(d,convexity=8) polygon(points);
}
module edge(upper) {
 if(upper) translate([0,H,0]) children(); else mirror([0,1,0]) children();
}
module anchor(x) {
 translate([x,0,0]) difference(){
  linear_extrude(floor_z+5.8) rr(-socket/2-1.8,lcd_gap+.15,socket+3.6,outer-lcd_gap-.15,.9);
  box(-socket/2,0,floor_z,socket,throat,7);
  box(-socket/2,throat-.1,floor_z,socket,3,winHi-floor_z);
  // Taper the outer corners above the window.
  translate([-6,0,0]) yz([[outer-1.1,floor_z+5.8],[outer+.1,floor_z+4.6],
                          [outer+.1,floor_z+6],[outer-1.1,floor_z+6]],12);
 }
}
// Leaf springs run parallel to the bed. The slot goes all the way through
// to keep the free end independent of the bezel. Positive q is outboard.
module pad_position(right,upper){
 edge(upper) translate([right?W:0,0,0]) scale([right?-1:1,1,1]) children();
}
module pad_slot(){
 box(1.05,-.56,-.1,8.35,2.38,frame_h+.2);
}
module edge_pad(seated=false){
 // Installed pose approximates deflection with a slight taper to the root.
 q=seated?.01:-pad_preload;
 difference(){
  linear_extrude(frame_h) polygon([
   [1.68,q+.32],[2.12,q],[4.32,q],[5.2,.18],[8.95,.22],
   [9.47,.16],[9.78,.16],[9.78,1.52],[9.34,1.52],
   [8.98,1.23],[4.4,1.20+q],[2.04,1.20+q],[1.68,.88+q]]);
  // Rear lead-in, clear of the active glass edge when installed.
  translate([1,0,0]) yz([[-.7,frame_h-1.35],[q,frame_h-.85],
      [.56,frame_h+.01],[-.7,frame_h+.01]],5.1);
 }
}
module frame(seated=false){
 difference(){
  union(){
   linear_extrude(floor_z+.6) difference(){
    rr(-wall,-wall,W+2*wall,H+2*wall,wall+.95);
    rr(-lcd_gap,-y_wall_gap,W+2*lcd_gap,H+2*y_wall_gap,.60);
   }
   // Continuous front bearing surface with a wider opening on the first layer.
   difference(){
    linear_extrude(face) rr(-wall,-wall,W+2*wall,H+2*wall,wall+.95);
    hull() for(z=[-.05,.5]) translate([0,0,z]) linear_extrude(.01)
     let(k=rim-.5+z) rr(k,k,W-2*k,H-2*k,1.2+rim-k);
    translate([0,0,.46]) linear_extrude(face) rr(rim,rim,W-2*rim,H-2*rim,1.2);
   }
   // U-shaped FPC recess, with an outboard guard.
   box(ax+socket/2+.12,H+lcd_gap+.1,0,bx-ax-socket-.24,guard-lcd_gap-.1,floor_z+.6);
  }
  box(f0,H-.6,face-.6,f1-f0,5,8);
  for(r=[false,true],u=[false,true]) pad_position(r,u) pad_slot();
  for(x=[ax,bx],u=[false,true]) edge(u)
   box(x-socket/2-.08,-.01,floor_z,socket+.16,wall+.2,2);
 }
 for(r=[false,true],u=[false,true]) pad_position(r,u) edge_pad(seated);
 for(x=[ax,bx],u=[false,true]) edge(u) anchor(x);
}
// Two long elastic hooks per rail. Flat printing puts bending in the XY plane.
// These are geometric clearance poses, not a spring simulation.
// The STL is relaxed. The socket restrains the arm when installed.
// At maximum compression the hook clears the throat by 0.05 mm.
function arm_q(pose) = pose=="seated" ? throat-.01 :
                       pose=="passing" ? throat-.05-snap_engagement : free_q;
module catch_end(pose="free"){
 L=floor_z; h=foot; q=arm_q(pose);
 // Leave room inside the foot for the longer hook to retract. Round the
 // slot end at the root and ease the last part of the insertion ramp.
 yz(concat([[-4.7,L],[-3.9,L-.2],[-.35,L-.2],[-.12,L],[.62,L],
     [.62,L+.38],[-.18,L+1.30],[-.18,L+3.45],[.95,L+7.6]],
     [for(a=[180:-10:0]) [1.90+.95*cos(a),h-3.1+.95*sin(a)]],
     [[2.85,h-3.6],[q-1.18,L+.65],[q-.97,L+.24],[q-.74,L+.24],
     [q+.22*snap_engagement,L+.92],[q+snap_engagement,L+2.32],
     [q+snap_engagement,shoulder],[q,shoulder],[arm_root,h-3.6],
     [arm_root,h-1],[3.15,h],[-1.9,h],[-3.3,h-1.4],[-3.3,L+6],
     [-7,L+3],[-7,L]]));
}
module jaw(usb){
 // Local y=0 is the long PCB edge. End slots slide on from the short edges.
 L=floor_z;
 a=usb?1.35:1.0; b=usb?4.25:4.65;
 tip=usb?3.02:bw;
 box(0,a,L,tip,b-a,base-L);
 box(0,a,base-.5,(usb?outside:hdmi_out)-end_gap,b-a,pcb_slot+1);
 box(0,a,base+pcb_slot,tip,usb?1.45:b-a,1.8);
 if(usb) box(0,2.7,base+pcb_slot,2.78,b-2.7,1.8);
 if(usb){
  // Clear the switch body and both optional 2.54 mm header strips.
  box(0,3.35,L,bw,.9,base-L);
 }
 // Lateral fences and gussets are outside the pin rows.
 yz([[-4,L],[-.24,L],[-.24,top-.1],[-1.95,top-.1],[-1.95,base-2],
     [-4,L+3]]);
}
module beam(usb=false,relief=side_exit,pose="free"){
 L=floor_z; y=pcb_y; t=y+26;
 difference(){
  union(){
   box(0,3,L,bw,H-6,3);
   box(0,y+3.8,L,bw,18.4,4.6);
   for(u=[false,true]) edge(u) catch_end(pose);
   translate([0,y,0]) jaw(usb);
   translate([0,t,0]) mirror([0,1,0]) jaw(usb);
   // Triangular stiffening along the longer free span.
   yz([[t+1,L+2],[H-3,L+2],[H-3,L+7],[H-9,L+5],[t+7,L+5],[t+1,L+7]]);
  }
  if(usb) for(s=[y,t-3.35]) box(3.02,s-.01,L-.5,bw,3.37,foot);
  // Optional right-angle lead exits at the last pin near the USB end.
  if(usb && relief){
   box(3.02,4,base-4.9,bw,y-3.75,5.1);
   box(3.02,t-.25,base-4.9,bw,H-t-3.75,5.1);
  }
  // Rounded truss lightening slots.
  for(i=[0:2]) translate([-.5,t+6+i*(H-t-12)/3,L+1.52])
   rotate([90,0,90]) linear_extrude(bw+1) rr(0,0,(H-t-12)/3-1.9,1.96,.85);
 }
}
function outer_face(usb)=usb ? bx+bw/2 : ax-bw/2;
module placed(usb,z=0){
 translate([outer_face(usb),0,z]) scale([usb?-1:1,1,1]) children();
}
module upright(usb,relief=side_exit,pose="free"){
 placed(usb) beam(usb,relief,pose);
}
// Start from the actual handed part. Rigid rotations only from here to the bed.
// HDMI: (-Y,-Z,+X). USB: (+Y,-Z,-X). Both have determinant +1.
module flat(usb,relief=side_exit) {
 a=usb?-90:90;
 translate([hook_reach+(usb?0:H),foot,0])
  rotate([0,-a,a]) translate([-outer_face(usb),0,0]) upright(usb,relief);
}
module rails(){
 for(i=[0,1]) translate([0,i*(foot-floor_z+6),0]) flat(i==1);
}
module plate(){
 assert(W>H+2*(hook_reach+rim+3));
 assert(H>2*(foot-floor_z+rim+6));
 translate([wall,outer,0])frame();
 translate([wall+(W-H)/2-hook_reach,outer+H/2-(foot-floor_z+3),0]) rails();
}
// Single hook coupon. Crop only the inboard tail, never the hook tip.
module clip(){
 translate([hook_reach,foot,0]) rotate([0,-90,90]) intersection(){
  catch_end();
  box(-1,-6,0,bw+2,hook_reach+7,foot+1);
 }
}
module trial(){
 translate([0,outer,0]) intersection(){
  translate([8-bx,0,0])frame();
  box(0,-outer-.1,-1,16,outer+2.6,foot);
 }
 translate([20,0,0]) clip();
}
// Left edge of the real frame, with both screen pads, two full sockets
// and a separate hook. Support the rest of the display during the test.
module fit(){
 cut=f0-.08;
 translate([wall,outer,0]) intersection(){
  frame();
  box(-wall-1,-outer-1,-1,cut+wall+1,H+2*outer+2,foot+2);
 }
 translate([wall+cut+4,outer+H/2-(foot-floor_z)/2,0]) clip();
}
// Reference geometry; dimensions from the 3672 drawing and STEP.
// The cable path and plug sleeves are envelopes, not vendor models.
module panel(){
 color("#b9c3c6") box(0,0,face+.10,W,H,lcd_t-.10);
 color("#142330") box(.1,.1,face,W-.2,H-.2,.12);
 color("#294e65") box(3,3,face-.02,W-6,H-6,.1);
}
module electronics(pins=false,plugs=false,simple=false){
 translate([pcb_x,pcb_y,base]){
 color("#203138") difference(){
  linear_extrude(1.6) rr(0,0,70,26,2.55);
  if(!simple) for(y=[2.6,23.4]) translate([2.65,y,-1]) cylinder(h=4,d=2.2);
  if(!simple) for(y=[1.57,24.43],i=[0:23]) translate([9.04+2.54*i,y,-1]) cylinder(h=4,d=1);
 }
 if(!simple) color("#c99b45") for(y=[1.57,24.43],i=[0:23])
  translate([9.04+2.54*i,y,1.56]) difference(){cylinder(d=1.75,h=.06);cylinder(d=1,h=.1);}
 color("#abb7c0"){
  box(-2.4,5.5,1.6,11.55,15,6.23);
  box(63.6,8.53,1.6,7.58,8.94,3.25);
  box(55.2,4.95,-1.85,15,16.1,1.85);
 }
 for(y=[4.84,21.04]){
  color("#596673") box(64.16,y-1.6,1.6,4.6,3.2,1.8);
  color("#f9e3b6") translate([66.46,y,3.4]) cylinder(d=2.45,h=.7);
 }
 color("#eee8d8") box(13.3,16.56,1.6,23.5,5.9,2.06);
 color("#0e141b"){
  box(32,6,1.6,12,9,1.4);
  box(55,6,1.6,4,4,1);
 }
 if(pins) for(y=[1.57,24.43]){
  color("#28313b") box(7.77,y-1.27,-2.54,60.96,2.54,2.54);
  if(simple) box(7.77,y-1.27,-8.54,60.96,2.54,11.54);
  else color("#dba64e") for(i=[0:23]) box(8.72+2.54*i,y-.32,-8.54,.64,.64,11.54);
 }
 if(plugs) color("#555962",.65){
  box(-32.4,1,1.6+3-7,30,24,14);
  box(71.18,5,1.6+1.6-5,56,16,10);
 }
 }
}
// A smooth return around the glass and a raised entry across the solder tails.
// This is only an illustrative routing envelope. Verify the actual bend by hand.
module ribbon(){
 x=pcb_x+25; y=pcb_y; r=1.35; c=back+1.2-r;
 path=[[y+22.46,top+1.2],[y+23.2,top+1.85],[y+26.25,top+1.85],
       [y+27.3,top+1.56],[y+28.5,top+.7],
       [H-21.4,back+4.3],[H-20.2,back+3.4],[H-19,back+3]];
 color("#eea541",.88){
  translate([x-10.5,0,0]) yz(concat(path,[for(i=[len(path)-1:-1:0]) path[i]+[0,.22]]),21);
  translate([x-11,0,0]) yz(concat([[H-19,back+3]],
   [for(a=[90:-10:-90]) [H+r*cos(a),c+r*sin(a)]],
   [for(a=[-90:10:90]) [H+(r+.22)*cos(a),c+(r+.22)*sin(a)]],
   [[H-19,back+3.22]]),47.5);
 }
}
module side_space(){
 // Keep the crossing of the FPC clear. Only the USB-side segment of row 2.
 box(pcb_x+7.77,4.35,base-4.4,60.96,pcb_y-4.35,4.3);
 box(pcb_x+37,pcb_y+26,base-4.4,31.73,H-4.35-pcb_y-26,4.3);
}
module assembly(d=0){
 color("#276374")frame(d==0);
 translate([0,0,d])panel();
 translate([0,0,2*d]){
  electronics(show_headers,show_plugs);
  if(side_exit)color("#e2b447",.45) side_space();
  if(d==0)ribbon();
  for(i=[0,1]) translate([0,0,d]) color("#de6b36") upright(i==1,side_exit,d==0?"seated":"free");
 }
}
module checks(){
 // Offset intentional seating faces by .01 to exclude coplanar contact.
 // A lone 1 mm cube at the origin denotes no positive-volume intersections.
 cube(1);
 // The hook can enter the window without hitting the rigid side of the foot.
 for(lift=[0,.5,1.5,2.5,3.0,3.5,4.5,5.5]) intersection(){
  translate([ax-bw/2,0,lift+.01]) edge(false) catch_end("passing");
  edge(false) anchor(ax);
 }
 if(side_exit)intersection(){
  side_space();
  union(){ribbon();frame();panel();for(i=[0,1]) upright(i==1,side_exit,"seated");}
 }
 intersection(){frame(true);translate([0,0,.01]) panel();}
 for(i=[0,1]) intersection(){
  upright(i==1,side_exit,"seated");
  union(){translate([0,0,-.01]) frame(true);panel();translate([0,0,.01])electronics(true,true,true);ribbon();}
 }
 intersection(){frame(true);union(){electronics(true,true,true);ribbon();}}
 intersection(){electronics(true,true,true);translate([0,.01,0]) ribbon();}
 intersection(){panel();translate([0,.01,0])ribbon();}
}
if(part=="assembly")assembly();
else if(part=="exploded")assembly(12);
else if(part=="plate")plate();
else if(part=="rails")rails();
else if(part=="fit")fit();
else if(part=="clip")clip();
else if(part=="ref_hdmi")upright(false);
else if(part=="ref_usb")upright(true,false);
else if(part=="ref_usb_gpio")upright(true,true);
else if(part=="frame")translate([wall,outer,0])frame();
else if(part=="hdmi")flat(false);
else if(part=="usb")flat(true);
else if(part=="usb_gpio")flat(true,true);
else if(part=="trial")trial();
else if(part=="checks")checks();
else assert(false,"Unknown part");
