/**
 * What a brush leaves on paper.
 *
 * Ink is kept as the light it takes away, for red, green and blue. Layers add up, and only at the end the paper is
 * seen through them (paper * exp(-ink)). So washes glaze over each other as real ones do.
 */

export const HEAD = `#version 300 es
precision highp float;precision highp int;precision highp sampler2D;
`

/** `n4`: four smooth random numbers at a place. `fbm`: a cloud. */
export const NOISE = `
uniform sampler2D uNoise;
vec4 n4(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);return texture(uNoise,(i+f+.5)/256.);}
float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<4;i++){s+=a*n4(p).x;p=mat2(1.6,1.2,-1.2,1.6)*p+17.13;a*=.5;}return s/.9375;}
/** 1 in clear air, 0 where the foot of a mountain is lost in mist. */
float mist(vec2 P,vec2 reach){float n=fbm(P*vec2(.0062,.013)+4.),m=fbm(P*vec2(.017,.04)+9.),d=reach.y-reach.x;
float k=1.-smoothstep(reach.x,reach.y,P.y+(n-.5)*d*1.25+(m-.5)*d*.45);return k*k*(3.-2.*k);}
`

/** Places are CSS pixels of the stage. `uView` is the part of it that is being painted: x, y, width, height. */
export const STROKE_VS = `${HEAD}
layout(location=0) in vec2 aP;layout(location=1) in vec4 aS;
uniform sampler2D uPar;uniform vec4 uView;
out vec4 vS;out vec2 vP;flat out vec4 p0;flat out vec4 p1;flat out vec4 p2;flat out vec4 p3;flat out vec4 p4;flat out vec4 p5;
void main(){int id=int(aS.w+.5);ivec2 q=ivec2((id%128)*6,id/128);
p0=texelFetch(uPar,q,0);p1=texelFetch(uPar,q+ivec2(1,0),0);p2=texelFetch(uPar,q+ivec2(2,0),0);p3=texelFetch(uPar,q+ivec2(3,0),0);p4=texelFetch(uPar,q+ivec2(4,0),0);p5=texelFetch(uPar,q+ivec2(5,0),0);
vS=aS;vP=aP;vec2 c=(aP-uView.xy)/uView.zw;gl_Position=vec4(c.x*2.-1.,1.-c.y*2.,0.,1.);}`

/**
 * `uMode` 0: the ink that stays where the brush put it. 1: the water that carries some of it away. 2: when the brush
 * came by, for a painting that appears stroke by stroke. 3: a stream, glazed straight onto the sheet.
 */
export const STROKE_FS = `${HEAD}
in vec4 vS;in vec2 vP;flat in vec4 p0;flat in vec4 p1;flat in vec4 p2;flat in vec4 p3;flat in vec4 p4;flat in vec4 p5;out vec4 o;
uniform sampler2D uPaper,uFront;uniform vec2 uStage,uMist;uniform float uPx,uOn,uDrops;uniform int uMode,uRocks;
uniform vec2 uRun;uniform vec3 uTint;
${NOISE}
void main(){
  float s=vS.x,d=vS.y,hw=max(vS.z,.28),len=p0.x,seed=p0.y,dens=p0.z,wet=p0.w;
  int kind=int(p4.w+.5);
  vec4 pp=texture(uPaper,vec2(vP.x,uStage.y-vP.y)/uStage);float grain=pp.r,fib=pp.g;
  float D=0.,cov=1.,e,u=clamp(s/len,0.,1.),ink=1.,pig=1.;
  if(kind>=4){
    // a drop: round, but the water went further along some fibres than others
    vec2 q=vS.xy;float R=vS.z,r=length(q);vec2 dir=q/max(r,1e-3);
    float lob=fbm(dir*1.3+seed)-.5,fine=n4(dir*5.+seed*2.3).x-.5,sp=p1.x;
    e=R-r+R*(lob*.9*sp+fine*.22*sp)+wet*(fib-.35)*min(3.,.5+R*.2);
    D=dens*(.78+.3*(n4(vP*.09+seed).x-.5)-p1.y*clamp(1.-r/R,0.,1.)+p4.z*wet*(exp(-max(e,0.)/1.2)+.5*exp(-max(e,0.)/(2.+R*.12))));
    if(kind==5)D=dens*smoothstep(1.,.0,r/R)*(.7+.6*fbm(vP*.03+seed));
    float aa=kind==5?1.:smoothstep(-.75*uPx,.75*uPx,e);
    D*=aa*mix(1.,.45+1.1*grain,p2.w);u=0.;s=0.;
  }else{
    float sd=d<0.?-1.:1.,v=d/hw;
    float dry=mix(p1.x,p1.y,u*u*(3.-2.*u));
    vec4 wa=n4(vec2(s*.021+seed*3.1,sd*4.3+seed)),wb=n4(vec2(s*.105+seed*5.7,sd*9.1+seed*2.));
    e=hw-abs(d);
    if(p5.x>0.&&s<p5.x)e=min(e,(1.-length(vec2((p5.x-s)/p5.x,d/hw)))*min(p5.x,hw));
    else if(p5.y>0.&&s>len-p5.y)e=min(e,(1.-length(vec2((s-len+p5.y)/p5.y,d/hw)))*min(p5.y,hw));
    else if(s<0.||s>len)e=-abs(s<0.?s:s-len);
    e+=(wa.x-.5)*min(hw*.34,7.)+(wb.y-.5)*min(hw*.16,2.4)+wet*(fib-.35)*min(3.4,.5+hw*.22);
    float K=clamp(hw*p3.w,1.6,34.),drift=(n4(vec2(s*.008+seed,seed)).x-.5)*.22;
    float b1=n4(vec2((v+drift)*K+seed*13.1,s*.0085+seed*7.7)).x,b2=n4(vec2((v+drift)*K*2.4+seed*5.3,s*.020+seed*1.7)).y,b3=n4(vec2((v+drift)*K*.42+seed*3.3,s*.0055+seed*2.2)).z;
    float con=(b1*.42+b2*.32+b3*.26)*.80+grain*.30-.05,cut=dry*1.02-.12;
    cov=smoothstep(cut-.045,cut+.085,con);
    e-=dry*hw*.34*(1.-b1)*smoothstep(.45,1.,abs(v));                   // outer hairs lose the paper first
    float aa=kind==1&&p3.w>1.?smoothstep(-p3.w,p3.w,e):smoothstep(-.75*uPx,.75*uPx,e),ramp=1.;   // a far wash lay on damp paper: no edge
    if(p1.z!=0.)ramp=mix(1.,pow(clamp(v*sign(p1.z)*.5+.5,0.,1.),p1.w),abs(p1.z));
    float ee=max(e,0.),rim=p4.z*wet*(exp(-ee/1.15)*1.05+exp(-ee/(3.+hw*.10))*.5);
    if(kind==1){
      cov=1.;                                                         // a wash: no hairs, but clouds that the water pushed about
      D=dens*((.55+.9*fbm(vP*.013+seed)+.25*(fbm(vP*.05+seed*2.)-.5))*ramp+rim*sqrt(ramp));
    }else if(kind==2){
      // a stream: mineral colour in the belly of the brush, ink in its outer hairs, a wet edge that crept into the paper
      float belly=1.-smoothstep(.35,1.,abs(v+(b3-.5)*.3));
      pig=(.62+.75*(b3*.5+b1*.5))*mix(.62,1.,belly);
      ink=smoothstep(.60,.80,b1*.55+b2*.45)*.55+smoothstep(.55,1.,abs(v))*(.35+.65*b2)*.55+exp(-ee/1.3)*.9*(.4+.6*wa.z);
      ink=ink*mix(1.25,.75,u)+1.2*exp(-max(s,0.)/(hw*2.2+4.))*(.35+.65*b1);
      float halo=(1.-aa)*smoothstep(-2.-min(hw,5.),0.,e+(fib-.3)*4.)*step(0.,s)*step(s,len);
      D=dens*(aa*cov+halo*.16);ink*=aa;aa=1.;cov=1.;
    }else{
      float pool=1.+wet*(.42*exp(-max(s,0.)/(hw*1.3+1.))+.25*exp(-max(len-s,0.)/(hw*.8+1.)));
      D=dens*(mix(1.08,.66,u)*ramp*pool*(.66+.68*(b3*.55+b1*.45))+rim*sqrt(ramp));
    }
    float uu=u+(n4(vP*.028+seed).x-.5)*.16;
    if(p4.x>0.)D*=smoothstep(0.,p4.x,uu);
    if(p4.y>0.)D*=1.-smoothstep(1.-p4.y,1.,uu);
    D*=aa*cov*mix(1.,.45+1.1*grain,p2.w);
  }
  if(uRocks>0){
    D*=mist(vP,uMist);
    if(uRocks>1&&p5.z>0.){vec2 j=(n4(vP*.16+3.).xy-.5)*5.+(n4(vP*.03+8.).xy-.5)*4.;                         // the edge a wet brush leaves around a rock
      float f=texelFetch(uFront,ivec2(max(gl_FragCoord.xy+j/uPx,vec2(0.))),0).r*255.;if(f>p5.z+.5)D=0.;else if(p5.w>0.&&f<p5.z-.5)D*=1.-p5.w;}
  }
  if(uMode==0)o=vec4(p2.rgb*D,D);
  else if(uMode==1){if(p3.z<=0.)discard;o=vec4(p2.rgb*D*p3.z,min(1.,abs(D)/max(abs(dens),1e-3)*1.4)*p3.z);}
  else if(uMode==2){if(abs(D)<.03)discard;o=vec4(mix(p3.x,p3.y,u));}
  else{
    // uRun.x: how far down the water has come. uRun.y: where a new delivery is on its way.
    float here=smoothstep(uRun.x+30.,uRun.x,s),ahead=uRun.y-s,bead=ahead>0.?exp(-ahead/(26.+hw*3.)):exp(ahead/(3.+hw*.4));
    bead*=step(-900.,uRun.y);
    if(uRun.y>-900.)o=vec4(exp(-(uTint*1.25+.32)*bead*smoothstep(0.,.3,D)*(1.1+.7*n4(vec2(d*.5+seed,s*.03)).x)*uOn/2.2),1.);
    else{
      // Where nothing ran yet the brush only lets a drop fall now and then.
      if(uDrops>0.){float at=mod(s,uDrops)-uDrops*.5,r=.9+1.1*n4(vec2(floor(s/uDrops)*.37+seed,seed)).x;D=1.5*(1.-smoothstep(r-.8,r+.8,length(vec2(at,d))));ink=.12;pig=1.;}
      D*=smoothstep(0.,64.,s+(n4(vP*.06+seed).x-.5)*34.);o=vec4(exp(-(ink*vec3(1.,1.02,1.08)+pig*uTint)*D*here*uOn/2.2),1.);}
  }
}`

/** Fibres of the paper mulberry. r adds height, g says where water runs, b is bark. */
export const FIBRE_FS = `${HEAD}
in vec4 vS;in vec2 vP;flat in vec4 p0;flat in vec4 p1;flat in vec4 p2;flat in vec4 p3;flat in vec4 p4;flat in vec4 p5;out vec4 o;
${NOISE}
void main(){float v=vS.y/max(vS.z,.2),a=max(0.,1.-v*v),u=clamp(vS.x/p0.x,0.,1.);
o=vec4(a*smoothstep(0.,.12,u)*smoothstep(1.,.85,u)*(.6+.6*n4(vec2(vS.x*.05+p0.y,p0.y)).x)*p2.xyz,0.);}`

/** A triangle over the whole target. `uv` is 0 to 1 in the part that is painted, and `uFit` is how much of the picture it is. */
export const FULL_VS = `${HEAD}
out vec2 uv;void main(){vec2 a=vec2(gl_VertexID&1,gl_VertexID>>1)*2.-1.;uv=a*.5+.5;gl_Position=vec4(a,0.,1.);}`

/** Height of the sheet: r height, g fibre, b bark, a thick and thin places of the pulp. */
export const PAPER_FS = `${HEAD}in vec2 uv;out vec4 o;uniform sampler2D uLong,uShort;uniform vec2 uStage,uTile;
${NOISE}
void main(){
  vec2 P=vec2(uv.x,1.-uv.y)*uStage;vec4 f=texture(uLong,uv)+texture(uShort,P/uTile);
  float cloud=fbm(P*.012)*.55+fbm(P*.041+9.)*.45;
  mat2 r1=mat2(.80,.60,-.60,.80),r2=mat2(.36,-.93,.93,.36);
  float g=n4(r1*P*.57).x*.36+n4(r2*P*1.21+31.).y*.40+n4(r2*P*.19+7.).z*.24,laid=.5+.5*sin(P.y*1.9+(fbm(P*.02)-.5)*3.);
  o=vec4(clamp(vec3(.42+(g-.5)*.34+(cloud-.5)*.26+f.r*.22+(laid-.5)*.04,f.g,f.b),0.,1.),cloud);
}`

/** The sheet under a lamp at the upper left. */
export const SHEET_FS = `${HEAD}in vec2 uv;out vec4 o;uniform sampler2D uPaper;uniform vec2 uStage;uniform vec3 uTone;
${NOISE}
float H(vec2 q){vec4 p=texture(uPaper,q);return p.r*.50+p.g*.10;}
void main(){
  vec2 e=.5/uStage;vec4 p=texture(uPaper,uv);
  float hx=H(uv+vec2(e.x,0.))-H(uv-vec2(e.x,0.)),hy=H(uv+vec2(0.,e.y))-H(uv-vec2(0.,e.y));
  vec3 L=normalize(vec3(-.52,.62,.75)),c=pow(uTone,vec3(2.2));
  c*=1.+(dot(normalize(vec3(-hx*1.15,-hy*1.15,1.)),L)/L.z-1.)*.62;
  float thread=smoothstep(.25,.95,p.g);
  c*=(1.+(p.a-.5)*.13)*(1.+thread*.050-.020*smoothstep(.10,.30,p.g)*(1.-thread));
  c=mix(c,c*vec3(.60,.47,.33),p.b*.75);
  float far=length((uv-vec2(.36,.70))*vec2(1.1,1.));c*=1.03-.13*far*far;
  o=vec4(pow(clamp(c,0.,1.),vec3(1./2.2)),1.);
}`

export const BLUR_FS = `${HEAD}in vec2 uv;out vec4 o;uniform sampler2D uT;uniform vec2 uD,uFit;
void main(){vec2 q=uv*uFit;vec4 s=texture(uT,q)*.1964;
s+=(texture(uT,q+uD*1.411)+texture(uT,q-uD*1.411))*.2969;s+=(texture(uT,q+uD*3.294)+texture(uT,q-uD*3.294))*.0945;s+=(texture(uT,q+uD*5.176)+texture(uT,q-uD*5.176))*.0104;o=s;}`

/** The most ink a dry picture can hold: `rgb = sqrt(ink / MOST_INK)`. Its alpha is when the brush came by. */
export const MOST_INK = 6

/** What stayed, and what the water carried into the paper around it: two reaches of blur, cut by the fibres. */
export const DRY_FS = `${HEAD}in vec2 uv;out vec4 o;
uniform sampler2D uCore,uCrossed,uNear,uFar,uPaper,uTime;uniform vec4 uView;uniform vec2 uStage,uFit,uHalf,uDot;
${NOISE}
void main(){
  vec2 q=uv*uFit,h=uv*uHalf,P=uView.xy+vec2(uv.x,1.-uv.y)*uView.zw;
  vec4 pp=texture(uPaper,vec2(P.x,uStage.y-P.y)/uStage);
  vec3 A=max(texture(uCore,q).rgb,0.)+max(texture(uCrossed,q).rgb,0.);
  vec4 a=texture(uNear,h),b=texture(uFar,h);
  float th=mix(.05,.40,clamp(fbm(P*.045+3.)*.75+n4(P*.31+5.).x*.25-pp.g*.55,0.,1.)),m1=smoothstep(th,th+.07,a.a),f1=m1*(1.-smoothstep(th+.02,th+.17,a.a));
  float th2=mix(.03,.34,clamp(fbm(P*.022+11.)*.85+n4(P*.31+5.).x*.15-pp.g*.35,0.,1.)),m2=smoothstep(th2,th2+.10,b.a),f2=m2*(1.-smoothstep(th2+.02,th2+.12,b.a));
  A+=a.rgb/max(a.a,.02)*(m1*.10+f1*.13)+b.rgb/max(b.a,.02)*(m2*.045+f2*.05);
  A*=1.-.30*smoothstep(.35,.9,pp.g);                                  // long fibres drink less: pale hairs inside the ink
  A*=1.+(.5-pp.r)*.55*exp(-A.g*.35);                                  // pigment settles in the hollows
  float t=1.;for(int i=0;i<9;i++){float w=float(i)*.7854;vec2 r=i==8?vec2(0.):vec2(cos(w),sin(w));t=min(t,min(texture(uTime,q+r*uDot*2.).r,texture(uTime,q+r*uDot*5.).r+.03));}
  o=vec4(sqrt(clamp(A/${MOST_INK}.,0.,1.)),t);
}`
