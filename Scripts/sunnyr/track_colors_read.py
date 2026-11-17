"""Print track names and color ids (Envi payload +154, +155) from a ProjectData file. Usage: python3 -I track_colors_read.py <ProjectData>"""
import sys
import os; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from projectdata_records import records
d=open(sys.argv[1],'rb').read(); s,recs,_=records(d)
for p,t,h,pl in recs:
    if t=='Envi' and len(pl)>170:
        n=pl[158]; nm=pl[160:160+n]
        if nm.startswith(b'Audio'): print(nm.decode(), pl[154], pl[155])
