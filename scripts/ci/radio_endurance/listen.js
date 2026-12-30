// Passive copy of one channel before the public player's AudioDestinationNode.
// No writes to the player, no media devices, no monitor mix returned.
class Listener extends AudioWorkletProcessor {
  constructor() {
    super();
    this.data=new Int16Array(16384);
    this.start=-1;this.used=0;this.done=false
    this.port.onmessage=()=>{this.done=true}
    this.end=null;this.holes=[]
    this.quanta=0
  }
  send(){
    if(!this.used)return;
    const wave=this.data.slice(0,this.used)
    this.port.postMessage({start:this.start,wave},[wave.buffer])
    this.used=0
  }
  process(channels,output) {
    if(this.done){
      this.send()
      this.port.postMessage({stop:this.end,stopCallback:currentFrame,quanta:this.quanta,holes:this.holes})
      return false
    }
    const samples=channels[0]?.[0],n=output[0][0].length
    if(this.end!==null&&this.end!==currentFrame){
      this.send()
      this.holes.push({expected:this.end,got:currentFrame,skipped:currentFrame-this.end})
    }
    this.end=currentFrame+n
    this.quanta++
    for(let i=0;i<n;i++){
      if(!this.used)this.start=currentFrame+i
      const sample=samples?.[i]??0
      this.data[this.used++]=Math.min(32767,Math.max(-32768,Math.round(sample*32768)))
      if(this.used===this.data.length)this.send()
    }
    return true;
  }
}
registerProcessor('listen',Listener)
