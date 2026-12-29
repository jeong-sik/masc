class Tones extends AudioWorkletProcessor {
  constructor(){
    super();
    this.size=Math.round(sampleRate/50);
    this.count=0;this.energy=0;
    this.tones=[500,1000,1500].map(hz=>{
      const angle=i=>Math.PI*2*hz*i/sampleRate;
      return {hz,r:0,s:0,re:Array.from({length:this.size},(_,i)=>Math.cos(angle(i))),im:Array.from({length:this.size},(_,i)=>Math.sin(angle(i)))};
    });
  }
  process(inputs,outputs){
    const signal=inputs[0]?.[0];
    if(!signal)return true;
    for(let j=0;j<signal.length;j++){
      const a=signal[j];
      this.energy+=a*a;
      for(const t of this.tones){t.r+=a*t.re[this.count];t.s+=a*t.im[this.count]}
      if(++this.count===this.size){
        let best=0,hz=0;
        for(const t of this.tones){
          const fraction=2*(t.r*t.r+t.s*t.s)/(this.size*Math.max(this.energy,1e-14));
          if(fraction>best){best=fraction;hz=t.hz}
          t.r=t.s=0;
        }
        this.port.postMessage({t:(currentFrame+j+1)/sampleRate,
            hz:best>.80&&this.energy/this.size>1e-6?hz:0,
            strength:Number(best.toFixed(5)),rms:Number((10*Math.log10(Math.max(1e-16,this.energy/this.size))).toFixed(3))});
        this.energy=this.count=0;
      }
    }
    return true;
  }
}
registerProcessor("tones",Tones);
