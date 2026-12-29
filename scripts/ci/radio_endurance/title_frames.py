"""Locate the actual title change in the decoded video, independently of the studio clock."""
import hashlib,statistics,subprocess
from fractions import Fraction

W,H,N=528,72,45
BYTES=W*H
FILTER="select='lt(n,45)+gte(n,1755)',crop=1056:144:640:728,scale=528:72:flags=area,format=gray"
threshold=bytes(int(x>=175) for x in range(256))
def mask(image):
    return int.from_bytes(image.translate(threshold),"little")
def anchor(images):
    # 3 disjoint samples, at least a second from the nominal cut.
    a,b,c=(mask(f) for f in images)
    return (a&b)|(b&c)|(c&a)

class Titles:
    def __init__(self,root):
        self.raw=root/"edges.gray"
        self.proof=root/"proof.gray"
        self.earlier=None
        self.items=[]
        self.contrast=[]
    def minute(self,index):
        data=self.raw.read_bytes()
        assert len(data)==2*N*BYTES
        if index:
            window=self.earlier+data[:N*BYTES]
            images=[window[i:i+BYTES] for i in range(0,len(window),BYTES)]
            prior,after=anchor(images[0:15:5]),anchor(images[-15::5])
            change=prior^after
            delta=change.bit_count()
            counts=[((mask(f)^prior)&change).bit_count() for f in images]
            # Classify the decoded bitmaps first. No access to the encoder's
            # selected frame or tone measurements until every minute is read.
            status=['-' if 10*k<=delta else '+' if 10*k>=9*delta else '?' for k in counts]
            first=next((j for j,x in enumerate(status) if x=='+'),None)
            sharp=(delta>=600 and first is not None and first>=3 and first<=len(status)-3 and
                   status==['-']*first+['+']*(len(status)-first))
            row=dict(minute=index+1,frame=index*1800+first-N if first is not None else None,
                prior=index*1800-N,discriminating=delta,states=''.join(status),pixels=counts,clear=sharp,
                sha256=hashlib.sha256(window).hexdigest())
            if first is not None and 0<first<len(images):
                row["agreement"]=round(min(1-counts[first-1]/max(1,delta),counts[first]/max(1,delta)),6)
                evidence=images[first-1]+images[first]
                with self.proof.open('ab') as fp:fp.write(evidence)
                row["crop"]="titles/%03d.png"%(len(self.contrast)+1)
                self.contrast.append(len(self.items))
            self.items.append(row)
        self.earlier=data[-N*BYTES:]
    def compare(self,out,report,audio,edges,slots,cuts):
        if self.contrast:
            (out/"titles").mkdir()
            subprocess.run(["ffmpeg","-nostdin","-v","error","-xerror","-filter_threads","1","-f","rawvideo",
                "-video_size",f"{W}x{2*H}","-pixel_format","gray","-framerate","1","-i",self.proof,
                "-threads:v","1","-c:v","png","-fps_mode","passthrough",out/"titles/%03d.png"],check=True)
            assert len(list((out/"titles").glob("*.png")))==len(self.contrast)
        origin=Fraction(report["first_video_pts"],90000)-audio["first"]*Fraction(audio["time_base"])
        sound=[[],[]]
        difference=[]
        for i,row in enumerate(self.items,1):
            row.update(before=cuts[i-1]["hz"],after=cuts[i]["hz"])
            if not row["clear"]:continue
            off=round(float(Fraction(row["frame"],30)+origin-i*60)*1000,3)
            row["title_from_minute_ms"]=off
            if slots:
                row["from_first_input_frames"]=row["frame"]-slots[i]["frame"]
                difference.append(row["from_first_input_frames"])
            dif=[]
            for ch in (0,1):
                edge=edges[(i-1)*2+ch]
                assert edge["second"]==i*60 and edge["channel"]==ch
                dif.append(round(edge["offset_ms"]-off,3))
                sound[ch].append(dif[-1])
            row["audio_after_title_ms"]=dif
        def spread(seq):
            if not seq:return None
            return dict(min=min(seq),median=round(statistics.median(seq),3),max=max(seq),first=seq[0],last=seq[-1])
        brief=dict(total=len(self.items),clear=len(sound[0]),ambiguous=[q["minute"] for q in self.items if not q["clear"]],
            after_title_ms=[spread(col) for col in sound],from_slot_frames=spread(difference),matched_slots=difference.count(0),
            changed_pixels=spread([q["discriminating"] for q in self.items]),
            agreement=spread([q['agreement'] for q in self.items if q.get('clear')]))
        return dict(filter=FILTER,threshold=175,minimum_pixels=600,window=2*N,summary=brief,transitions=self.items)
