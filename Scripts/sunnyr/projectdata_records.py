"""Walk the record stream of a Logic Pro ProjectData file (read-only).

Usage: python3 -I projectdata_records.py <path/to/ProjectData>
Record = 36-byte header (byte-reversed 4CC tag at +0, u64 payload length at +28) + payload.
See docs/sunnyr/track-colors-research.md.
"""
import struct,sys,collections
def records(d):
    # find start: first offset after 0x3c header where a consistent walk begins
    start=None
    for o in range(0x3c+36, len(d)-36):
        t=d[o:o+4]
        if all(65<=b<=122 for b in t):
            ok=True; p=o
            for _ in range(20):
                if p+36>len(d): ok=False;break
                L=struct.unpack_from('<Q',d,p+28)[0]
                if L>len(d): ok=False;break
                p+=36+L
                if p==len(d): break
                if not all(32<=b<=126 for b in d[p:p+4]): ok=False;break
            if ok: start=o;break
    p=start; out=[]
    while p+36<=len(d):
        t=d[p:p+4][::-1].decode('latin1'); L=struct.unpack_from('<Q',d,p+28)[0]
        out.append((p,t,d[p:p+36],d[p+36:p+36+L])); p+=36+L
    return start,out,p
if __name__=='__main__':
    d=open(sys.argv[1],'rb').read()
    s,recs,end=records(d)
    print('start',s,'records',len(recs),'end',end,'filelen',len(d))
    print(collections.Counter(r[1] for r in recs).most_common(30))
