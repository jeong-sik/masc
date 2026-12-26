/** Words that are inked, and what is laid over the dry painting: veils, flames, smoke, scrolls, seals. */

import { HEAD, MOST_INK, NOISE } from './brush-shaders'

/** Triangles in CSS pixels of the stage, with one number at each corner. */
export const SHAPE_VS = `${HEAD}layout(location=0) in vec3 aP;uniform vec4 uView;out float k;out vec2 vP;
void main(){k=aP.z;vP=aP.xy;vec2 c=(aP.xy-uView.xy)/uView.zw;gl_Position=vec4(c.x*2.-1.,1.-c.y*2.,0.,1.);}`
export const FRONT_FS = `${HEAD}in float k;out vec4 o;void main(){o=vec4(k/255.);}`

/** Bare paper, laid over what is there: a rock hides the one behind it, a candle the water, a wisp of mist what is under a name. */
export const VEIL_FS = `${HEAD}in float k;in vec2 vP;out vec4 o;uniform sampler2D uSheet;uniform vec2 uStage;
${NOISE}
void main(){float a=k*smoothstep(0.,.5,k+(fbm(vP*.05)-.5)*.5*(1.-k));o=vec4(texture(uSheet,vec2(vP.x,uStage.y-vP.y)/uStage).rgb*a,a);}`

/** Which way the strokes of a letter run, from the slope of the blurred letter. */
export const SLOPE_FS = `${HEAD}in vec2 uv;out vec4 o;uniform sampler2D uT;uniform vec2 uE,uFit;
void main(){vec2 q=uv*uFit;float x=texture(uT,q+vec2(uE.x,0.)).a-texture(uT,q-vec2(uE.x,0.)).a,y=texture(uT,q+vec2(0.,uE.y)).a-texture(uT,q-vec2(0.,uE.y)).a;o=vec4(x*x,y*y,x*y,1.)*60.;}`

/** Drags the hairs of the brush along every stroke of a letter. 0 what stays, 1 what the water carries, 2 when. */
export const WORD_FS = `${HEAD}in vec2 uv;out vec4 o;uniform sampler2D uMark,uSlope,uPaper;uniform vec4 uView;uniform vec2 uStage,uFit,uPx;uniform float uDry,uRough;uniform int uPart;
${NOISE}
vec2 along(vec2 q){vec3 S=texture(uSlope,q*uFit).rgb;float a=.5*atan(2.*S.z,S.x-S.y)+1.5708;return vec2(cos(a),sin(a));}
void main(){
  if(uPart==2){if(texture(uMark,uv).a<.2)discard;o=vec4(uv.x*.8);return;}
  vec2 P=uView.xy+vec2(uv.x,1.-uv.y)*uView.zw,step_=1.7/uView.zw;vec4 pp=texture(uPaper,vec2(P.x,uStage.y-P.y)/uStage);
  vec2 dir=along(uv);float b=0.,w=0.;
  for(int k=0;k<2;k++){vec2 at=uv,dd=dir*(k==0?1.:-1.);
    for(int i=0;i<12;i++){float g=1.-float(i)/13.;b+=n4(at*uView.zw*.62+uView.xy).x*g;w+=g;vec2 e=along(at);if(dot(e,dd)<0.)e=-e;dd=e;at+=dd*step_;}}
  b=clamp((b/w-.5)*3.6+.5,0.,1.);
  vec2 j=((n4(P*.22+2.).xy-.5)*1.3+(n4(P*.07+7.).xy-.5)*1.8)*uRough/uView.zw;
  vec4 m=texture(uMark,uv+j);float in_=smoothstep(.12,.88,m.a);if(in_<.02)discard;
  float dry=uDry*(.25+.75*smoothstep(.40,.72,fbm(P*.022+13.))),cov=smoothstep(dry*.95-.14,dry*.95+.16,b*.88+pp.r*.16+.02);
  float D=in_*mix(cov,1.,.15)*(.72+.55*b)*(1.+.25*(1.-smoothstep(.6,1.,texture(uMark,uv+j*2.).a)));
  vec3 col=m.rgb/max(m.a,.01)*14.8*D;
  o=uPart==0?vec4(col,D):vec4(col*.35,min(1.,D*1.3)*.35);
}`

/** A square of the stage. `q` is 0 to 1 in it from the lower left, `vP` the place on the stage. */
export const SQUARE_VS = `${HEAD}uniform vec4 uBox,uView;out vec2 q;out vec2 vP;
void main(){q=vec2(gl_VertexID&1,gl_VertexID>>1);vP=uBox.xy+vec2(q.x,1.-q.y)*uBox.zw;vec2 c=(vP-uView.xy)/uView.zw;gl_Position=vec4(c.x*2.-1.,1.-c.y*2.,0.,1.);}`

export const COPY_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform sampler2D uT;uniform vec2 uStage;void main(){o=vec4(texture(uT,vec2(vP.x,uStage.y-vP.y)/uStage).rgb,1.);}`

/** A dry picture, seen as the ink it is. `uNow` runs from 0 to 1 while it is written, `uOn` thins it with water. */
export const SHOW_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform sampler2D uT;uniform float uNow,uOn;
void main(){vec4 p=texture(uT,q);vec3 A=p.rgb*p.rgb*${MOST_INK}.;if(uNow<1.)A*=smoothstep(p.a,p.a+.08,uNow*1.08);o=vec4(exp(-A*uOn/2.2),1.);}`

export const FLAME_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform vec3 uCol;uniform float uT,uSeed,uOn,uSize,uLean;uniform bool uTwo;
${NOISE}
float tongue(vec2 p,float w){float y=clamp(p.y,0.,1.),half_=w*pow(y+.02,.42)*pow(1.-y,.78)*1.75;return abs(p.x)-half_+max(0.,-p.y)*2.+max(0.,p.y-1.)*2.;}
void main(){
  vec2 p=vec2((q.x-.5)*2.4,q.y*1.9-.32);float t=uT+uSeed*7.;
  float sway=(n4(vec2(t*.9,uSeed*3.)).x-.5)*.20+(n4(vec2(t*2.7,uSeed*5.)).y-.5)*.07+uLean,lick=(n4(vec2(p.y*3.-t*2.4,uSeed+2.)).x-.5)*.10*smoothstep(.2,1.,p.y);
  vec2 r=p;r.x-=sway*p.y*p.y+lick;r.y*=1.+(n4(vec2(t*1.7,uSeed)).z-.5)*.10;
  float d;
  if(uTwo){vec2 a=r-vec2(-.13,0.),b=r-vec2(.14,0.);a.x+=a.y*.10;b.x-=b.y*.08;d=min(tongue(a,.27),tongue(b/vec2(1.,.90),.27));}else d=tongue(r,.34);
  float px=1.4/uSize,body=smoothstep(px,-px,d),hair=n4(vec2(r.x*26.,r.y*3.-t*1.2)+uSeed*9.).x,core=smoothstep(.02,.30,-d+.05-abs(p.y-.30)*.16);
  vec3 A=uCol*body*(1.10-.95*core+.55*exp(d*26.))*(.72+.5*hair)+vec3(.05,.16,.62)*body*core*.40;
  A+=vec3(1.)*smoothstep(px*1.2,0.,abs(d+px*.4)*mix(1.,2.2,hair))*.55*smoothstep(-.02,.05,p.y);          // a thin line of ink around it
  A+=uCol*exp(-dot(p-vec2(0.,.42),p-vec2(0.,.42))*2.6)*(1.-body)*.13*smoothstep(0.,.12,q.x)*smoothstep(1.,.88,q.x)*smoothstep(1.,.9,q.y)*smoothstep(0.,.08,q.y);   // warmth in the paper
  o=vec4(exp(-A*uOn/2.2),1.);
}`

/** A ribbon that turns while it climbs: broad where we see its face, a hair where we see its edge. */
export const SMOKE_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform float uT,uSeed,uOn;uniform vec4 uBox;
${NOISE}
void main(){
  float len=uBox.w,y=q.y*len,x=(q.x-.5)*uBox.z,h=q.y,t=uT*.62,A=0.,amp=min(uBox.z*.18,2.5+len*.15)*smoothstep(0.,.62,h);
  for(int i=0;i<2;i++){
    float f=float(i),seed=uSeed+f*.41,ph=y*.082-(t+f*1.7)*1.8+seed*4.;if(f>.5&&len<44.)break;
    float c=(sin(ph)+(n4(vec2(y*.021-(t+f*1.7)*.6,seed*5.)).x-.5)*1.5)*amp*(1.-.25*f),face=abs(sin(ph*.5+.7+seed*2.));
    float w=mix(.7,1.+(f<.5?7.5:3.2)*face*smoothstep(4.,58.,y),smoothstep(0.,12.,y)),d=(x-c)/w,hair=n4(vec2(d*4.5+uSeed*9.,y*.020-t*.4)).x,wear=.62*smoothstep(.35,1.,h);
    float a=mix(1.5,.62,smoothstep(0.,40.,y))*(1.-smoothstep(.70,1.,h+(n4(vec2(x*.16,t+f)).y-.5)*.22));
    A+=smoothstep(1.12,.86,abs(d))*(.22+.95*pow(clamp(d*.5+.5,0.,1.),1.8)+.45*exp(-abs(abs(d)-.92)*9.))*(.55+.75*hair)*smoothstep(wear-.08,wear+.10,hair+.10)*a*(f<.5?1.:.55)*smoothstep(0.,3.,y);
  }
  o=vec4(exp(-vec3(1.12,1.,.88)*A*uOn*1.05/2.2),1.);
}`

/** A scroll that hangs from the top: whiter paper, its shadow, and the lower end still rolled up. */
export const SCROLL_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform sampler2D uSheet;uniform vec2 uStage;uniform vec4 uRect;uniform float uRoll;
${NOISE}
float box(vec2 p,vec2 a,vec2 b,float r){vec2 c=(a+b)*.5,h=(b-a)*.5,d=abs(p-c)-h+r;return length(max(d,0.))+min(max(d.x,d.y),0.)-r;}
void main(){
  float R=uRoll;vec2 a=uRect.xy,b=a+uRect.zw,P=vP;
  float edge=(n4(vec2(P.y*.12,a.x)).x-.5)*1.5+(n4(vec2(P.y*.5,a.x+3.)).x-.5)*.7,inX=min(P.x-a.x+edge,b.x-P.x+edge),roll=b.y;
  float s1=box(P-vec2(7.,8.),a-vec2(0.,40.),b+vec2(0.,R),3.),s2=box(P-vec2(5.,12.),vec2(a.x-2.,roll-R),vec2(b.x+2.,roll+R),R);
  vec4 c=vec4(.16,.14,.12,.30*exp(-max(s1,0.)*max(s1,0.)/90.)+.34*exp(-max(s2,0.)*max(s2,0.)/70.));
  float onSheet=smoothstep(-.6,.6,inX)*step(P.y,roll),ry=(P.y-roll)/R,e=min(P.x-a.x,b.x-P.x)+3.5,onRoll=smoothstep(-.6,.6,e)*smoothstep(1.05,.95,abs(ry));
  if(onSheet>0.){
    vec3 col=pow(texture(uSheet,vec2(P.x,uStage.y-P.y)/uStage).rgb*vec3(1.045,1.05,1.05),vec3(2.2));
    float d=roll-P.y;                                                 // the sheet lifts towards the roll
    col*=(1.-.30*exp(-d/9.)+.05*exp(-pow((d-26.)/12.,2.)))*(1.-.10*exp(-P.y/7.))*(1.-.10*exp(-inX/1.6));
    c=mix(c,vec4(pow(col,vec3(1./2.2)),1.),onSheet);
  }
  if(onRoll>0.){
    float dif=clamp(dot(vec3(0.,-ry,sqrt(max(0.,1.-ry*ry))),normalize(vec3(-.45,.62,.75))),0.,1.),f=n4(vec2(P.x*.9,ry*3.)).x*.5+n4(vec2(P.x*.16,ry*9.)).y*.5;
    vec3 col=pow(vec3(.93,.905,.85),vec3(2.2))*(.34+.80*dif)*(.92+.16*f);
    if(e<3.6)col*=.62+.30*(.5+.5*sin(length(vec2(e*2.6,ry*R))*3.));     // the end of the roll shows its turns
    c=mix(c,vec4(pow(col,vec3(1./2.2)),1.),onRoll);
  }
  o=vec4(c.rgb*c.a,c.a);
}`

/** Seal paste, pressed by hand: thicker at the rim, thin where the stone did not touch. */
export const SEAL_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform sampler2D uCut,uPaper;uniform vec2 uStage;uniform vec3 uInk;uniform float uOn;
${NOISE}
void main(){
  float pg=texture(uPaper,vec2(vP.x,uStage.y-vP.y)/uStage).r;vec2 j=(n4(vP*.42).xy-.5)*.030+(n4(vP*.13).xy-.5)*.022;
  float cut=texture(uCut,q+j).r,soft=textureLod(uCut,q+j,2.5).r,touch=smoothstep(.20,.42,fbm(vP*.085)*.70+pg*.42+n4(vP*1.1).x*.12);
  float m=smoothstep(.42,.62,cut)*mix(.55,1.,touch),D=m*(1.05+.45*n4(vP*1.1).x*pg+.50*smoothstep(.95,.55,soft)*m);
  o=vec4(exp(-uInk*(D+smoothstep(.1,.5,soft)*(1.-m)*.04)*uOn/2.2),1.);
}`

/** The sheet is torn: under it the dark of the table, around it the white of torn fibres, one lip lifted from the light. */
export const TEAR_FS = `${HEAD}in vec2 q;in vec2 vP;out vec4 o;uniform sampler2D uPaper;uniform vec2 uStage;uniform vec4 uBox;uniform float uTurn,uLong,uSeed,uOn;
${NOISE}
void main(){
  vec2 d=vP-(uBox.xy+uBox.zw*.5),n=vec2(cos(uTurn),sin(uTurn)),p=vec2(dot(d,vec2(-n.y,n.x)),dot(d,n));
  float fib=texture(uPaper,vec2(vP.x,uStage.y-vP.y)/uStage).g,a=p.x/uLong;
  p.y+=(n4(vec2(p.x*.055,uSeed)).x-.5)*uLong*.34+(n4(vec2(p.x*.21,uSeed+4.)).y-.5)*4.;                       // it wanders as torn paper does
  float open_=max(0.,1.-a*a),half_=uLong*.19*pow(open_,.62);
  float up=-p.y-half_*(.8+.5*n4(vec2(p.x*.16,uSeed+7.)).x),down=p.y-half_*(.8+.5*n4(vec2(p.x*.16,uSeed+11.)).x),out_=max(up,down);
  float hair=n4(vec2(p.x*.9,p.y*.14+uSeed)).x*.6+n4(vec2(p.x*2.3,p.y*.2)).y*.4,lip=(2.+uLong*.075)*open_*(.55+.9*hair)*(1.+.5*fib);
  float hole=smoothstep(.5,-.5,out_+hair*2.2-1.),rim=smoothstep(.6,-.6,out_-lip)*step(.001,open_);
  float shade=exp(-max(0.,down-lip)/(3.+uLong*.10))*smoothstep(-2.,0.,down-lip)*smoothstep(1.12,.7,abs(a))*.42;   // the lower lip throws a shadow
  vec3 dark=mix(vec3(.105,.070,.052),vec3(.20,.135,.095),n4(vP*.05).x*.6+n4(vec2(vP.x*.03,vP.y*.8)).x*.4);
  dark*=mix(.35,1.,smoothstep(0.,uLong*.22,-up));                                                                  // and the upper one keeps the light out
  vec4 c=vec4(vec3(.16,.13,.10),shade);
  c=mix(c,vec4(vec3(.985,.975,.945)*(.86+.18*hair),1.),rim);
  c=mix(c,vec4(dark,1.),hole);
  c.a*=max(.2,uOn);o=vec4(c.rgb*c.a,c.a);
}`
