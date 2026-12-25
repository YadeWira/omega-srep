# -m7 round trips on inputs with near repeats: the range-checked build and
# the normal one, this with a tiny cache and 3 threads, must write the same archive.
import random,subprocess,sys,os,hashlib
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__))); import osr_decoder
# seed count checked-build normal-build workdir
seed=int(sys.argv[1]); R=random.Random(seed); EXE={'chk':sys.argv[3],'b1':sys.argv[4]}; W=f'{sys.argv[5]}/rt{seed}'; os.makedirs(W,exist_ok=True)
def gen():
    n=R.choice([0,1,3,200,5000,200000,900000]); b=bytearray(R.randbytes(min(n,R.choice([1,2,3,5,300,60000]))))
    while len(b)<n:
        k=R.random(); 
        if k<.25: b+=R.randbytes(R.randint(1,3000))
        else:
            d=R.choice([1,2,3,4,5,7,R.randint(1,len(b)),R.randint(1,len(b))]); d=min(d,len(b)); L=R.choice([40,600,5000,150000]); s=len(b)-d
            for i in range(R.randint(1,L)): b.append(b[s+i])
            for _ in range(R.choice([0,1,5,60])):
                q=len(b)-1-R.randrange(min(L,len(b)));
                w=R.choice([1,2,4,7]); 
                for j in range(q,min(q+w,len(b))): b[j]=(b[j]+R.choice([1,255,7]))&255
    return bytes(b[:n])
stat=[0,0]
for it in range(int(sys.argv[2])):
    d=gen(); open(W+'/i','wb').write(d); o=['-m7','--seed=1',R.choice(['-b4kb','-b5000b','-b64kb','-b1','-b32']),R.choice(['-l32','-l64','-l128','-l512']),'--align=%d'%R.choice([1,3,16])]
    h=set()
    for exe,env in(('chk',{}),('b1',{'OSREP_NEAR_CACHE':'1','OSREP_LR_BUF':'70000','OSREP_LR_PIECE':'5000','OSREP_NEAR_THREADS':'3'})):
        r=subprocess.run([EXE[exe],*o,W+'/i',W+'/a'],env={**os.environ,**env},capture_output=True,text=True)
        assert r.returncode==0,(seed,it,exe,o,r.stderr)
        a=open(W+'/a','rb').read(); h.add(hashlib.md5(a).digest())
    assert len(h)==1,('differs',seed,it,o)
    ar=osr_decoder.Archive(a) if len(d)<300000 else None
    if ar:
        o_,p_,d_=ar.limits; bl=ar.blocks
        assert o_==max([b[0] for b in bl]+[0]) and d_==max([m[2] for m in ar.matches]+[0]),(seed,it,o,ar.limits)
        mp=max([b[3]-b[2] for b in bl]+[0]); assert mp<=p_<=mp+3 and (bl or p_==0),(seed,it,o,mp,p_)
    r=subprocess.run([EXE['chk'],'-d',W+'/a',W+'/b'],capture_output=True,text=True); assert r.returncode==0 and open(W+'/b','rb').read()==d,(seed,it,o,r.stderr)
    r=subprocess.run([EXE['chk'],'--verify',W+'/a'],capture_output=True,text=True); assert r.returncode==0,r.stderr
    r=subprocess.run([EXE['chk'],'-d',W+'/a','-'],capture_output=True); assert r.stdout==d
    stat[0]+=1; stat[1]+=len(d)>5000 and len(a)<len(d)*.7
print(seed,'ok',stat)
