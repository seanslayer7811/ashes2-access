import sys,struct
sys.path.insert(0,'tools')
from pe64 import PE
pe=PE()
rva_dir,size=pe.dirs[3]; o=pe.off(pe.base+rva_dir)
lo=int(sys.argv[1],16)-pe.base; hi=int(sys.argv[2],16)-pe.base
for i in range(size//12):
    b,e,u=struct.unpack_from('<III',pe.data,o+i*12)
    if lo<=b<=hi:
        uo=pe.off(pe.base+u); flags=pe.data[uo]>>3; cnt=pe.data[uo+2]
        print(hex(pe.base+b),hex(pe.base+e),'chained' if flags&4 else '', 'prolog',pe.data[uo+1])
