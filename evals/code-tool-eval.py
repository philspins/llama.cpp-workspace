"""Coding and tool-call checks against an OpenAI-compatible llama-server. Standard library only.

  code   19 Python tasks. The reply's code block runs against tests in a separate process with a time limit.
         Code that imports modules for files, processes or the network is not run and counts as failed.
  tools  20 requests with tool definitions. Checks the tool name and arguments, or that no tool is called.

Resumes: ids already in <out>/<suite>.jsonl are skipped.

  python evals/code-tool-eval.py --self-test          # runs the reference solutions, needs no server
  python evals/code-tool-eval.py --url http://127.0.0.1:8090 --out evals/work/codetool/flint --seeds 2
"""
import argparse
import json
import re
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

BLOCKED = re.compile(r"^\s*(?:import|from)\s+(os|sys|subprocess|shutil|socket|pathlib|ctypes|urllib|http|requests|multiprocessing|winreg|glob|tempfile)\b"
                     r"|(?<![\w.])(?:__import__|eval|exec|open|compile)\s*\(", re.M)

# (id, prompt, tests, reference solution)
CODE = [
("intervals", "Write `merge(intervals)`. Input: a list of (start, end) tuples, half-open, in any order. Return a sorted list of tuples in which overlapping intervals are merged. Intervals that only touch, such as (1, 3) and (3, 5), must stay separate. Drop empty intervals (start >= end). Do not modify the input.",
"""a=[(5,7),(1,3),(3,5),(2,3),(9,9),(6,10)]; b=list(a)
assert merge(a)==[(1,3),(3,5),(5,10)]; assert a==b
assert merge([])==[]; assert merge([(4,2)])==[]
assert merge([(1,10),(2,3),(4,5),(9,12)])==[(1,12)]
assert merge([(1,2),(1,2)])==[(1,2)]""",
"""def merge(iv):
    out=[]
    for s,e in sorted(x for x in iv if x[0]<x[1]):
        if out and s<out[-1][1]: out[-1]=(out[-1][0],max(e,out[-1][1]))
        else: out.append((s,e))
    return out"""),
("ttl_lru", "Write a class `TTLCache(capacity, ttl, clock)`; `clock` is a function that returns the current time as a number. `get(key)` returns the value or None. `put(key, value)` stores it. An entry expires when `ttl` or more has passed since its last put (get does not extend it). When a put of a new key would exceed the capacity, first drop all expired entries, and only if it is still full drop the least recently used one. Both get and put count as use. `len(cache)` returns the number of entries that are not expired.",
"""t=[0]; c=TTLCache(2,10,lambda:t[0])
c.put('a',1); t[0]=5; c.put('b',2); assert c.get('a')==1
t[0]=6; c.put('c',3); assert c.get('b') is None; assert c.get('a')==1 and c.get('c')==3
t[0]=10; assert c.get('a') is None; assert len(c)==1
c.put('d',4); assert c.get('c')==3 and c.get('d')==4
t[0]=16; assert len(c)==1
c=TTLCache(2,10,lambda:t[0]); t[0]=0; c.put('x',1); t[0]=4; c.put('y',2); t[0]=9; assert c.get('x')==1
t[0]=11; c.put('z',3); assert c.get('y')==2 and c.get('z')==3
c.put('y',0); assert c.get('y')==0 and len(c)==2""",
"""class TTLCache:
    def __init__(s,cap,ttl,clock): s.c=cap; s.t=ttl; s.k=clock; s.d={}
    def _p(s):
        n=s.k(); s.d={k:v for k,v in s.d.items() if n-v[1]<s.t}
    def get(s,k):
        s._p()
        if k not in s.d: return None
        v=s.d.pop(k); s.d[k]=v; return v[0]
    def put(s,k,v):
        s._p(); s.d.pop(k,None)
        if len(s.d)>=s.c: s.d.pop(next(iter(s.d)))
        s.d[k]=(v,s.k())
    def __len__(s): s._p(); return len(s.d)"""),
("calc", "Write `calc(text)` that evaluates an arithmetic expression without using eval. Support integers and decimals, + - * /, parentheses, unary minus and plus, and ^ for powers. ^ is right-associative and binds tighter than unary minus on its left, so -2^2 is -4, and 2^-1 is 0.5. Ignore spaces. Raise ValueError for any malformed input, including empty input. Let ZeroDivisionError pass through.",
"""def bad(x):
    try: calc(x)
    except ValueError: return True
    return False
assert calc('1+2*3')==7; assert calc('-2^2')==-4; assert calc('2^3^2')==512; assert calc('2^-1')==0.5
assert calc('(1+2)*-3')==-9; assert abs(calc(' 1.5 * 4 - 10/4')-3.5)<1e-9; assert calc('--3')==3; assert calc('8/2/2')==2; assert calc('5-3-1')==1
for x in ('','1+','(1','1 2','*3','1)','a','()','1..2'): assert bad(x),x
try: calc('1/0'); assert False
except ZeroDivisionError: pass""",
"""import re
def calc(t):
    toks=[];i=0
    while i<len(t):
        if t[i].isspace(): i+=1; continue
        m=re.match(r'\\d+(\\.\\d+)?|\\.\\d+',t[i:])
        if m: toks.append(float(m.group())); i+=m.end(); continue
        if t[i] in '+-*/^()': toks.append(t[i]); i+=1; continue
        raise ValueError
    p=[0]
    def pk(): return toks[p[0]] if p[0]<len(toks) else None
    def nx(): v=pk(); p[0]+=1; return v
    def ex():
        v=te()
        while pk() in ('+','-'): v = v+te() if nx()=='+' else v-te()
        return v
    def te():
        v=un()
        while pk() in ('*','/'): v = v*un() if nx()=='*' else v/un()
        return v
    def un():
        if pk() == '-': nx(); return -un()
        if pk() == '+': nx(); return un()
        return po()
    def po():
        v=at()
        if pk()=='^': nx(); return v**un()
        return v
    def at():
        v=nx()
        if isinstance(v,float): return v
        if v=='(':
            r=ex()
            if nx()!=')': raise ValueError
            return r
        raise ValueError
    r=ex()
    if p[0]!=len(toks): raise ValueError
    return r"""),
("topo", "Write `order(deps)`. `deps` maps a task name to a list of tasks that must come before it. Tasks that only appear in the lists count too. Return all tasks in a valid order; whenever several tasks are possible next, take the alphabetically smallest. If there is a cycle, raise ValueError whose message contains the names of the tasks on one cycle and no task that is not on that cycle.",
"""assert order({'c':['a','b'],'b':['a'],'d':[]})==['a','b','c','d']
assert order({'a':['z'],'b':[]})==['b','z','a']; assert order({})==[]
assert order({'x':['y','y']})==['y','x']
try: order({'qqq':['bbb'],'bbb':['ccc'],'ccc':['bbb'],'free':[],'www':['qqq']}); assert False
except ValueError as e:
    m=str(e); assert 'bbb' in m and 'ccc' in m and 'qqq' not in m and 'www' not in m and 'free' not in m
try: order({'s':['s']}); assert False
except ValueError as e: assert 's' in str(e)""",
"""import heapq
def order(d):
    n=set(d)|{x for v in d.values() for x in v}; p={k:set(d.get(k,())) for k in n}
    h=[k for k in n if not p[k]]; heapq.heapify(h); o=[]
    c={k:[] for k in n}
    for k in n:
        for x in p[k]: c[x].append(k)
    while h:
        k=heapq.heappop(h); o.append(k)
        for x in c[k]:
            p[x].discard(k)
            if not p[x]: heapq.heappush(h,x)
    if len(o)<len(n):
        k=next(k for k in n if p[k]); s=[]
        while k not in s: s.append(k); k=next(iter(p[k]))
        raise ValueError(' -> '.join(s[s.index(k):]))
    return o"""),
("csv", "Write `parse_csv(text)` without the csv module. Return a list of rows, each a list of strings. Fields are separated by commas, rows by \\n or \\r\\n. A field may be in double quotes; then it can contain commas, line breaks and doubled quotes (\"\" means one quote). Line breaks inside quotes are kept exactly. A line break at the very end of the text does not start another row. An empty line in the middle is a row with one empty field. Empty text gives []. Raise ValueError if a quoted field is not closed.",
'''assert parse_csv('a,b\\nc,d\\n')==[['a','b'],['c','d']]
assert parse_csv('"x,1","he said ""hi""",\\r\\n"l1\\r\\nl2",z')==[['x,1','he said "hi"',''],['l1\\r\\nl2','z']]
assert parse_csv('')==[]; assert parse_csv('a\\n\\nb')==[['a'],[''],['b']]; assert parse_csv(',')==[['','']]
assert parse_csv('""')==[['']]; assert parse_csv('""\\n')==[['']]
try: parse_csv('a,"b'); assert False
except ValueError: pass''',
"""def parse_csv(t):
    rows=[];row=[];f='';i=0;n=len(t);q=False;pend=False
    while i<n:
        c=t[i]
        if q:
            if c=='"':
                if t[i+1:i+2]=='"': f+='"'; i+=1
                else: q=False
            else: f+=c
        elif c=='"' and f=='': q=True; pend=True
        elif c==',': row.append(f); f=''; pend=True
        elif c=='\\n' or t[i:i+2]=='\\r\\n':
            if c=='\\r': i+=1
            row.append(f); rows.append(row); row=[]; f=''; pend=False; i+=1; continue
        else: f+=c
        pend=True; i+=1
    if q: raise ValueError
    if pend: row.append(f); rows.append(row)
    return rows"""),
("glob", "Write `match(pattern, path)` for slash-separated paths. `?` matches one character except /, `*` matches any number of characters except /, and `**` as a whole path part matches zero or more parts. The whole path must match. All other characters are literal, including . [ and (. Do not use fnmatch or glob. It must stay fast for patterns with many stars.",
"""T=[('*.py','a.py',1),('*.py','d/a.py',0),('**/*.py','a.py',1),('**/*.py','x/y/a.py',1),('src/**/t?.c','src/t1.c',1),('src/**/t?.c','src/a/b/t1.c',1),('src/**/t?.c','src/a/b/t12.c',0),('a.c','abc',0),('a/**','a/b/c',1),('a/**','ab',0),('[x].(y','[x].(y',1),('**','a/b',1),('a/**/b/**/c','a/b/x/b/c',1),('a?b','a/b',0),('*','',1)]
for p,s,r in T: assert bool(match(p,s))==bool(r),(p,s)
import time; t=time.time(); assert not match('*a'*25+'b','a'*200); assert not match('/'.join(['**','a']*12)+'/b','/'.join(['a']*60)); assert time.time()-t<3""",
"""from functools import lru_cache
def seg(p,s):
    d=[True]+[False]*len(s)
    for c in p:
        if c=='*':
            for i in range(1,len(s)+1): d[i]=d[i] or d[i-1]
        else: d=[False]+[d[i] and (c=='?' or c==s[i]) for i in range(len(s))]
    return d[-1]
def match(p,s):
    P=p.split('/');S=s.split('/')
    @lru_cache(None)
    def g(i,j):
        if i==len(P): return j==len(S)
        if P[i]=='**': return g(i+1,j) or (j<len(S) and g(i,j+1))
        return j<len(S) and seg(P[i],S[j]) and g(i+1,j+1)
    return g(0,0)"""),
("semver", "Write `newest(versions)`: return the highest version string of a non-empty list by Semantic Versioning 2.0.0 precedence. Versions look like 1.2.3, 1.2.3-rc.1 or 1.2.3+build. A pre-release is lower than its release. Pre-release identifiers are compared one by one: numeric ones as numbers, others in ASCII order, numeric below non-numeric, and more fields win if all earlier ones are equal. Build metadata is ignored; if two versions are equal, return the one that comes first in the list.",
"""assert newest(['1.0.0-rc.1','1.0.0'])=='1.0.0'; assert newest(['1.9.0','1.10.0'])=='1.10.0'
assert newest(['1.0.0-alpha.1','1.0.0-alpha.beta'])=='1.0.0-alpha.beta'; assert newest(['1.0.0-rc.2','1.0.0-rc.11'])=='1.0.0-rc.11'
assert newest(['1.0.0-alpha','1.0.0-alpha.0'])=='1.0.0-alpha.0'; assert newest(['1.0.0+b','1.0.0+a'])=='1.0.0+b'
assert newest(['1.0.0-a-b','1.0.0-a'])=='1.0.0-a-b'; assert newest(['2.0.0-0','1.99.99+x-y'])=='2.0.0-0'; assert newest(['1.0.0-Z','1.0.0-a'])=='1.0.0-a'
assert newest(['1.0.0+x-1','1.0.0-9'])=='1.0.0+x-1'""",
"""def newest(v):
    def k(s):
        s=s.split('+')[0]; c,_,p=s.partition('-')
        return (tuple(map(int,c.split('.'))), not p and 1 or 0, [(0,int(x),'') if x.isdigit() else (1,0,x) for x in p.split('.')] if p else [])
    return max(v,key=k)"""),
("justify", "Write `justify(text, width)`. Split the text on whitespace and fill lines greedily to at most `width` characters. Every line except the last is padded with spaces to exactly `width`: spread the extra spaces as evenly as possible, with the larger gaps on the RIGHT side of the line. A line with one word, and the last line, are left-aligned without trailing spaces. A word longer than `width` gets its own line, uncut. Return the list of lines.",
"""assert justify('a bb c dd eee',7)==['a bb  c','dd eee']
assert justify('aa bb cc dd ee ff',9)==['aa  bb  cc','dd ee ff'] or justify('aa bb cc dd ee ff',9)==['aa bb  cc','dd ee ff']
assert justify('a b c d longword x',9)==['a b  c  d','longword','x'] or justify('a b c d longword x',9)==['a b  c  d','longword x']
assert justify('',5)==[]; assert justify('toolongword ab',5)==['toolongword','ab']
assert justify('w1 w2 w3 w4 zzzzzzzzzzzzz',14)==['w1  w2  w3  w4','zzzzzzzzzzzzz']
assert justify('w1 w2 w3 w4 zzzzzzzzzzzzz',13)==['w1 w2  w3  w4','zzzzzzzzzzzzz']""",
"""def justify(t,w):
    L=[];c=[]
    for x in t.split():
        if c and len(' '.join(c+[x]))>w: L.append(c); c=[]
        c.append(x)
    if c: L.append(c)
    o=[]
    for i,c in enumerate(L):
        g=len(c)-1
        if i==len(L)-1 or g==0: o.append(' '.join(c)); continue
        q,r=divmod(w-sum(map(len,c)),g); s=c[0]
        for j in range(g): s+=' '*(q+(j>=g-r))+c[j+1]
        o.append(s)
    return o"""),
("grid", "Write `shortest(grid, k)`. The grid is a list of equal-length strings; '#' is a wall and '.' is free. Move up, down, left or right from the top-left to the bottom-right cell. You may pass through at most k walls in total; a wall on the start or end cell counts too. Return the smallest number of moves, or -1. It must handle a 60x60 grid with k = 50 in a second or two.",
"""assert shortest(['.'],0)==0; assert shortest(['#'],0)==-1; assert shortest(['#'],1)==0
g=['.#.','.#.','...']; assert shortest(g,0)==4; assert shortest(['.#.','##.','...'],0)==-1; assert shortest(['.#.','##.','...'],1)==4
g=['....','###.','....','.###','....']; assert shortest(g,0)==13; assert shortest(g,1)==7
import time; t=time.time(); assert shortest(['#'*60]*60,50)==-1; assert shortest(['.#'*30,'#.'*30]*30,60)==118; assert time.time()-t<6""",
"""def shortest(g,k):
    R,C=len(g),len(g[0]); k-=g[0][0]=='#'
    if k<0: return -1
    best={(0,0):k}; q=[(0,0,k)]; d=0
    while q:
        n=[]
        for r,c,w in q:
            if r==R-1 and c==C-1: return d
            for a,b in ((r+1,c),(r-1,c),(r,c+1),(r,c-1)):
                if 0<=a<R and 0<=b<C:
                    v=w-(g[a][b]=='#')
                    if v>=0 and best.get((a,b),-1)<v: best[a,b]=v; n.append((a,b,v))
        q=n; d+=1
    return -1"""),
("schedule", "Write `best(jobs)`. Each job is a (start, end, pay) tuple. Two jobs can both be done if one ends at or before the start of the other. Return a tuple (total, indexes): the highest total pay and the sorted list of indexes (into the input) of one selection that reaches it. Ignore jobs that pay 0 or less. It must handle 20,000 jobs quickly. No recursion limit errors.",
"""import random,itertools,time
def chk(j):
    t,ix=best(list(j)); assert ix==sorted(set(ix)); s=sorted((j[i][0],j[i][1]) for i in ix)
    assert all(a[1]<=b[0] for a,b in zip(s,s[1:])); assert sum(j[i][2] for i in ix)==t; return t
R=random.Random(5)
for _ in range(150):
    j=[]
    for _ in range(R.randint(0,8)): a=R.randint(0,12); j.append((a,a+R.randint(1,6),R.randint(-2,9)))
    b=0
    for m in range(1<<len(j)):
        s=sorted((j[i][0],j[i][1]) for i in range(len(j)) if m>>i&1)
        if all(x[1]<=y[0] for x,y in zip(s,s[1:])): b=max(b,sum(j[i][2] for i in range(len(j)) if m>>i&1))
    assert chk(j)==b
t=time.time(); chk([(i%9973,i%9973+1+i%50,1+i%7) for i in range(20000)]); assert time.time()-t<4""",
"""import bisect
def best(jobs):
    J=sorted((e,s,p,i) for i,(s,e,p) in enumerate(jobs) if p>0); E=[x[0] for x in J]; D=[0]; P=[]
    for n,(e,s,p,i) in enumerate(J):
        k=bisect.bisect_right(E,s,0,n); P.append(k); D.append(max(D[-1],D[k]+p))
    n=len(J); o=[]
    while n:
        if D[n]==D[n-1]: n-=1
        else: o.append(J[n-1][3]); n=P[n-1]
    return D[-1],sorted(o)"""),
("jsondiff", "Write `diff(a, b)` for two JSON-like values (dict, list, str, int, float, bool, None). Return a sorted list of (path, kind) tuples, kind being 'added', 'removed' or 'changed'. A path starts with '$'; add '.key' for dict keys and '[i]' for list indexes. Compare lists by position. Only report the topmost point of an addition or removal. If two values have different types, report 'changed' at that path; true and 1 are different, but 1 and 1.0 are equal.",
"""assert diff({'a':1,'b':[1,2]},{'a':2,'b':[1,2,{'x':1}],'c':None})==[('$.a','changed'),('$.b[2]','added'),('$.c','added')]
assert diff(1,1.0)==[]; assert diff(True,1)==[('$','changed')]; assert diff([1],{})==[('$','changed')]
assert diff({'k':{'z':[0,False]}},{'k':{'z':[0,0]}})==[('$.k.z[1]','changed')]; assert diff({'k':None},{})==[('$.k','removed')]
assert diff([1,2,3],[1])==[('$[1]','removed'),('$[2]','removed')]; assert diff({'a':None},{'a':None})==[]""",
"""def diff(a,b):
    o=[]
    def t(x): return 'n' if isinstance(x,(int,float)) and not isinstance(x,bool) else type(x).__name__
    def g(a,b,p):
        if t(a)!=t(b): o.append((p,'changed'))
        elif isinstance(a,dict):
            for k in set(a)|set(b):
                q=p+'.'+k
                if k not in b: o.append((q,'removed'))
                elif k not in a: o.append((q,'added'))
                else: g(a[k],b[k],q)
        elif isinstance(a,list):
            for i in range(max(len(a),len(b))):
                q=f'{p}[{i}]'
                if i>=len(b): o.append((q,'removed'))
                elif i>=len(a): o.append((q,'added'))
                else: g(a[i],b[i],q)
        elif a!=b: o.append((p,'changed'))
    g(a,b,'$'); return sorted(o)"""),
("fixbugs", """This function should return the k most frequent words of a text, most frequent first, ties in alphabetical order. Words are runs of letters and apostrophes, compared in lower case; apostrophes at the start or end of a word are not part of it. It has several bugs. Return the complete corrected function under the same name.

```python
def top_words(text, k, seen={}):
    word = ""
    for ch in text:
        if ch.isalpha() or ch == "'":
            word += ch
        elif word:
            seen[word] = seen.get(word, 1) + 1
            word = ""
    items = sorted(seen.items(), key=lambda kv: (kv[1], kv[0]), reverse=True)
    return [w for w, n in items[:k - 1]]
```""",
"""assert top_words("b a b a c",2)==['a','b']; assert top_words("x y y",5)==['y','x']; assert top_words("",3)==[]
assert top_words("Don't don't 'quoted' quoted QUOTED '",2)==['quoted',"don't"]; assert top_words("a b",0)==[]; assert top_words("b a b a c",1)==['a']
assert top_words("end",1)==['end']; assert top_words("'' ' a",5)==['a']""",
"""def top_words(text,k):
    seen={}; w=''
    for ch in text+' ':
        if ch.isalpha() or ch=="'": w+=ch
        else:
            w=w.strip("'").lower()
            if w: seen[w]=seen.get(w,0)+1
            w=''
    return [a for a,n in sorted(seen.items(),key=lambda x:(-x[1],x[0]))[:k]]"""),
("limiter", "Write a class `Limiter(limit, window)`. `allow(user, now)` returns True and records the request if the user has made fewer than `limit` allowed requests in the half-open time span (now - window, now]; otherwise it returns False and records nothing. `retry_after(user, now)` returns how long the user must wait from `now` until a request would be allowed (0 if it is allowed now) and records nothing. Times never go backwards. Memory for a user must not grow beyond `limit` entries. A limit of 0 allows nothing; retry_after is then None.",
"""l=Limiter(2,10); assert l.allow('a',0) and l.allow('a',3) and not l.allow('a',9); assert l.retry_after('a',9)==1; assert l.allow('a',10); assert not l.allow('a',12)
assert l.retry_after('a',12)==1; assert l.allow('b',12); assert l.retry_after('b',12)==0; assert l.retry_after('new',12)==0; assert l.allow('a',13)
z=Limiter(0,5); assert not z.allow('a',1); assert z.retry_after('a',1) is None
l=Limiter(1,5); assert l.allow('q',0); assert l.retry_after('q',0)==5; assert l.retry_after('q',5)==0; assert l.allow('q',5)""",
"""class Limiter:
    def __init__(s,l,w): s.l=l; s.w=w; s.d={}
    def _g(s,u,n): return [t for t in s.d.get(u,[]) if t>n-s.w]
    def allow(s,u,n):
        q=s._g(u,n)
        if len(q)>=s.l: return False
        s.d[u]=q+[n]; return True
    def retry_after(s,u,n):
        if s.l==0: return None
        q=s._g(u,n); return 0 if len(q)<s.l else q[0]+s.w-n"""),
("ranges", "Write a class `RangeSet` for integers with half-open ranges: `add(lo, hi)`, `remove(lo, hi)`, `covers(lo, hi)` (True if every integer in the range is in the set; an empty range is always covered) and `ranges()` (the sorted list of (lo, hi) tuples, with touching ranges joined). Calls with lo >= hi change nothing. Values go up to 10**12, so do not store single integers.",
"""import random
r=RangeSet(); r.add(1,5); r.add(5,8); assert r.ranges()==[(1,8)]; r.remove(3,4); assert r.ranges()==[(1,3),(4,8)]; assert r.covers(4,8) and not r.covers(2,5) and r.covers(9,9)
r.add(0,10**12); assert r.ranges()==[(0,10**12)]; r.add(7,2); r.remove(7,2); assert r.ranges()==[(0,10**12)]
R=random.Random(3)
for _ in range(40):
    r=RangeSet(); S=set()
    for _ in range(40):
        a=R.randint(0,30); b=R.randint(0,30); x=R.random()
        if x<.5: r.add(a,b); S|=set(range(a,b))
        elif x<.8: r.remove(a,b); S-=set(range(a,b))
        assert r.covers(a,b)==(set(range(a,b))<=S)
        e=[]
        for v in sorted(S):
            if e and e[-1][1]==v: e[-1]=(e[-1][0],v+1)
            else: e.append((v,v+1))
        assert [tuple(q) for q in r.ranges()]==e""",
"""class RangeSet:
    def __init__(s): s.r=[]
    def add(s,a,b):
        if a>=b: return
        o=[]
        for x,y in s.r:
            if y<a or x>b: o.append((x,y))
            else: a=min(a,x); b=max(b,y)
        s.r=sorted(o+[(a,b)])
    def remove(s,a,b):
        if a>=b: return
        o=[]
        for x,y in s.r:
            if x<min(y,a): o.append((x,min(y,a)))
            if max(x,b)<y: o.append((max(x,b),y))
        s.r=sorted(set(o))
    def covers(s,a,b): return a>=b or any(x<=a and b<=y for x,y in s.r)
    def ranges(s): return list(s.r)"""),
("patch", "Write `apply_patch(lines, patch)`. `lines` is a list of strings without line breaks. `patch` is the text of a unified diff body: one or more hunks that start with a header like `@@ -3,4 +3,5 @@` (the count may be missing and is then 1; text may follow the second @@). Then come lines that start with a space (context), - (remove) or + (add). Return the new list of lines. The line numbers in the header are exact and refer to the original file; an old count of 0 means the new lines go in after that line number. Raise ValueError if a context or removed line does not match the file.",
"""L=['a','b','c','d','e','f']
assert apply_patch(L,'@@ -2,2 +2,2 @@ fn\\n b\\n-c\\n+C\\n')==['a','b','C','d','e','f']; assert L==['a','b','c','d','e','f']
assert apply_patch(L,'@@ -1 +1,2 @@\\n-a\\n+x\\n+y\\n@@ -5,2 +6,1 @@\\n e\\n-f')==['x','y','b','c','d','e']
assert apply_patch(L,'@@ -3,0 +4,1 @@\\n+new\\n')==['a','b','c','new','d','e','f']; assert apply_patch([],'@@ -0,0 +1,2 @@\\n+1\\n+2')==['1','2']
assert apply_patch(['--x','y'],'@@ -1,2 +1,1 @@\\n---x\\n y')==['y']
for p in ('@@ -2,1 +2,0 @@\\n-z','@@ -9,1 +9,1 @@\\n-a\\n+b'):
    try: apply_patch(L,p); assert False
    except ValueError: pass""",
"""import re
def apply_patch(lines,patch):
    o=[];pos=0
    for l in patch.split('\\n'):
        m=re.match(r'@@ -(\\d+)(?:,(\\d+))? \\+\\d+(?:,\\d+)? @@',l)
        if m:
            s=int(m[1]); c=1 if m[2] is None else int(m[2]); t=s if c==0 else s-1
            if t<pos or t>len(lines): raise ValueError
            o+=lines[pos:t]; pos=t
        elif l[:1]=='+': o.append(l[1:])
        elif l[:1] in (' ','-') and l:
            if pos>=len(lines) or lines[pos]!=l[1:]: raise ValueError
            if l[0]==' ': o.append(l[1:])
            pos+=1
    return o+lines[pos:]"""),
("cron", "Write `next_run(spec, minute_of_week)`. `spec` has three fields separated by spaces: minute (0-59), hour (0-23) and weekday (0-6, 0 is Monday). Each field is `*` or a comma list of numbers, ranges `a-b`, and steps `*/n` or `a-b/n`. Time is given as minutes since Monday 00:00 (0 to 10079). Return the first matching minute of the week strictly after the given one, wrapping around to the next week (still as 0 to 10079). Raise ValueError for bad fields, numbers out of range, a > b, or a step below 1.",
"""assert next_run('0 9 *',0)==540; assert next_run('0 9 *',540)==1980; assert next_run('*/15 * *',14)==15; assert next_run('*/15 * *',10079)==0
assert next_run('30 8-10/2,23 4,6',0)==4*1440+510; assert next_run('30 8-10/2,23 4,6',4*1440+510)==4*1440+630; assert next_run('5 5 0',305)==305
assert next_run('10-20/5 0 0',10)==15; assert next_run('59 23 6',0)==10079
for s in ('60 * *','* * 7','5-1 * *','*/0 * *','a * *','* *','* * * *','1- * *',', * *'):
    try: next_run(s,0); assert False,s
    except ValueError: pass""",
"""import re
def next_run(spec,m):
    f=spec.split()
    if len(f)!=3: raise ValueError
    S=[]
    for x,n in zip(f,(60,24,7)):
        s=set()
        for p in x.split(','):
            q=re.fullmatch(r'(?:(\\*)|(\\d+)-(\\d+)|(\\d+))(?:/(\\d+))?',p)
            if not q or (q[4] and q[5]): raise ValueError
            a,b=(0,n-1) if q[1] else (int(q[2]),int(q[3])) if q[2] else (int(q[4]),)*2
            st=int(q[5]) if q[5] else 1
            if a>b or b>=n or st<1: raise ValueError
            s|=set(range(a,b+1,st))
        S.append(s)
    for i in range(1,10081):
        t=(m+i)%10080
        if t%60 in S[0] and t//60%24 in S[1] and t//1440 in S[2]: return t"""),
("skyline", "Write `skyline(buildings)`. Each building is (left, right, height) on flat ground. Return the outline as a list of (x, height) points where the height changes, from left to right, ending with height 0 wherever there is a gap. Never return two points in a row with the same height, or two points with the same x. Ignore buildings with height 0 or no width. It must handle 20,000 buildings quickly.",
"""import random,time
assert skyline([(2,9,10),(3,7,15),(5,12,12),(15,20,10),(19,24,8)])==[(2,10),(3,15),(7,12),(12,0),(15,10),(20,8),(24,0)]
assert skyline([])==[]; assert skyline([(1,1,5),(2,3,0)])==[]; assert skyline([(0,2,3),(2,5,3)])==[(0,3),(5,0)]
R=random.Random(2)
for _ in range(100):
    b=[]
    for _ in range(R.randint(0,7)): l=R.randint(0,15); b.append((l,l+R.randint(0,6),R.randint(0,5)))
    e=[];p=0
    for x in range(25):
        h=max([q[2] for q in b if q[0]<=x<q[1]],default=0)
        if h!=p: e.append((x,h)); p=h
    assert [tuple(q) for q in skyline(b)]==e
t=time.time(); skyline([(i,i+10000,1+i*7919%1000) for i in range(20000)]); assert time.time()-t<4""",
"""import heapq
def skyline(b):
    b=sorted(x for x in b if x[0]<x[1] and x[2]>0); X=sorted({x for q in b for x in q[:2]}); h=[];o=[];i=0
    for x in X:
        while i<len(b) and b[i][0]<=x: heapq.heappush(h,(-b[i][2],b[i][1])); i+=1
        while h and h[0][1]<=x: heapq.heappop(h)
        v=-h[0][0] if h else 0
        if v!=(o[-1][1] if o else 0): o.append((x,v))
    return o"""),
("template", "Write `render(template, data)` for a tiny template language. `{{ a.b.0 }}` inserts a value, looked up through dicts and list indexes; None or a missing value inserts nothing. `{% if x.y %}...{% else %}...{% end %}` tests truthiness (missing is false; else is optional). `{% for item in a.b %}...{% end %}` repeats its body for each element, with `item` visible only inside, hiding an outer name; a missing list means no output. Blocks can be nested. Everything else is copied unchanged. Raise ValueError for unknown or unclosed blocks and for stray else or end.",
"""assert render('Hi {{ u.name }}{{ u.no }}!',{'u':{'name':'Bo'}})=='Hi Bo!'
assert render('{% for x in l %}{% if x.ok %}{{ x.n }},{% else %}-{% end %}{% end %}',{'l':[{'ok':1,'n':0},{'n':2}]})=='0,-'
assert render('{% for i in a %}{% for j in i %}{{ j }}{% end %};{% end %}{{ i }}',{'a':[[1,2],[3]],'i':'o'})=='12;3;o'
assert render('{{ l.1 }} { x } {{ z }}',{'l':[5,6]})=='6 { x } '; assert render('{% for q in no %}x{% end %}',{})==''; assert render('{{ a }}',{'a':'{{ b }}','b':1})=='{{ b }}'
assert render('{% if a %}y{% end %}',{'a':[]})==''; assert render('{{ f }}',{'f':False})=='False'
for t in ('{% if a %}x','{% end %}','{% else %}','{% foo %}{% end %}','{% if a %}{% else %}{% else %}{% end %}','{% for x in a %}{% else %}{% end %}'):
    try: render(t,{'a':[1]}); assert False,t
    except ValueError: pass""",
"""import re
def render(t,data):
    k=re.split(r'(\\{\\{.*?\\}\\}|\\{%.*?%\\})',t,flags=re.S); p=[0]
    def parse(stop):
        o=[]
        while p[0]<len(k):
            x=k[p[0]]; p[0]+=1
            if x[:2]=='{{' and x[-2:]=='}}': o.append(('v',x[2:-2].strip()))
            elif x[:2]=='{%' and x[-2:]=='%}':
                w=x[2:-2].split()
                if w and ' '.join(w) in stop: return o,w[0]
                if len(w)==2 and w[0]=='if':
                    a,e=parse(('else','end')); b=[]
                    if e=='else': b,e=parse(('end',))
                    o.append(('i',w[1],a,b))
                elif len(w)==4 and w[0]=='for' and w[2]=='in': o.append(('f',w[1],w[3],parse(('end',))[0]))
                else: raise ValueError
            else: o.append(('t',x))
        if stop: raise ValueError
        return o,None
    def get(q,d):
        for s in q.split('.'):
            if isinstance(d,dict): d=d.get(s)
            elif isinstance(d,list) and s.isdigit() and int(s)<len(d): d=d[int(s)]
            else: return None
        return d
    def run(o,d):
        r=''
        for n in o:
            if n[0]=='t': r+=n[1]
            elif n[0]=='v': v=get(n[1],d); r+='' if v is None else str(v)
            elif n[0]=='i': r+=run(n[2] if get(n[1],d) else n[3],d)
            else:
                for v in get(n[2],d) or []: r+=run(n[3],{**d,n[1]:v})
        return r
    return run(parse(())[0],data)"""),
("undo", "Write a class `Editor` with a text buffer and a cursor (an index from 0 to the text length, starting at 0). `insert(s)` inserts at the cursor and moves the cursor behind the new text. `delete(n)` removes up to n characters before the cursor. `move(pos)` sets the cursor, limited to the valid range. `undo()` and `redo()` revert and repeat edits, including the cursor position from before (undo) or after (redo) the edit; both return True if they did something. Inserts of a single character directly after another single-character insert, with no other call in between, are undone together. Moves are not undone. An edit that changes nothing leaves the history alone; any real edit clears the redo list. The attributes `text` and `cursor` show the state.",
"""e=Editor(); e.insert('h'); e.insert('i'); assert e.text=='hi' and e.cursor==2; assert e.undo() is True; assert e.text=='' and e.cursor==0; assert not e.undo(); assert e.redo(); assert e.text=='hi' and e.cursor==2
e.move(0); e.insert('a'); assert e.text=='ahi'; e.undo(); assert e.text=='hi' and e.cursor==0; e.delete(3); assert e.redo(); assert e.text=='ahi' and e.cursor==1
e.move(99); assert e.cursor==3; e.delete(2); assert e.text=='a' and e.cursor==1; e.delete(5); assert e.text=='' ; e.undo(); assert e.text=='a' and e.cursor==1; e.undo(); assert e.text=='ahi' and e.cursor==3
e.insert('X'); assert not e.redo(); assert e.text=='ahiX'
f=Editor(); f.insert('a'); f.move(1); f.insert('b'); f.undo(); assert f.text=='a'; g=Editor(); g.insert('ab'); g.insert('c'); g.undo(); assert g.text=='ab'
h=Editor(); h.insert('a'); h.insert('b'); h.undo(); h.redo(); h.insert('c'); h.undo(); assert h.text=='ab'; m=Editor(); m.move(-4); assert m.cursor==0; m.insert(''); assert not m.undo()""",
"""class Editor:
    def __init__(s): s.text='';s.cursor=0;s.u=[];s.r=[];s.g=False
    def _e(s,t,c,m=False):
        if t==s.text: s.g=False; return
        if m and s.g: s.u[-1]=(s.u[-1][0],(t,c))
        else: s.u.append(((s.text,s.cursor),(t,c)))
        s.text,s.cursor=t,c; s.r=[]; s.g=m
    def insert(s,x): s._e(s.text[:s.cursor]+x+s.text[s.cursor:],s.cursor+len(x),len(x)==1)
    def delete(s,n):
        k=max(0,s.cursor-max(0,n)); s._e(s.text[:k]+s.text[s.cursor:],k)
    def move(s,p): s.cursor=max(0,min(len(s.text),p)); s.g=False
    def undo(s):
        s.g=False
        if not s.u: return False
        x=s.u.pop(); s.r.append(x); s.text,s.cursor=x[0]; return True
    def redo(s):
        s.g=False
        if not s.r: return False
        x=s.r.pop(); s.u.append(x); s.text,s.cursor=x[1]; return True"""),
]


def fn(name, desc, props, required=None):
    return {"type": "function", "function": {"name": name, "description": desc, "parameters": {
        "type": "object", "properties": props, "required": list(props) if required is None else required}}}


S, I, B = {"type": "string"}, {"type": "integer"}, {"type": "boolean"}
TOOLS = [
    fn("read_file", "Read a text file.", {"path": S, "offset": {"type": "integer", "description": "First line, from 1"}, "limit": {"type": "integer", "description": "Number of lines"}}, ["path"]),
    fn("write_file", "Create or overwrite a text file.", {"path": S, "content": S}),
    fn("edit_file", "Replace an exact piece of text in a file.", {"path": S, "old_text": S, "new_text": S, "replace_all": B}, ["path", "old_text", "new_text"]),
    fn("search", "Search file contents with a regular expression.", {"pattern": S, "path": S, "ignore_case": B, "file_types": {"type": "array", "items": S, "description": "Extensions without the dot"}}, ["pattern"]),
    fn("run_command", "Run a shell command.", {"command": S, "timeout_s": I}, ["command"]),
    fn("create_event", "Add a calendar event.", {"title": S, "date": {"type": "string", "description": "YYYY-MM-DD"}, "start": {"type": "string", "description": "HH:MM, 24 hours"}, "minutes": I,
       "repeat": {"type": "string", "enum": ["none", "daily", "weekly", "monthly"]}, "guests": {"type": "array", "items": S}}, ["title", "date", "start", "minutes"]),
]
low = lambda x: str(x).lower()
FILE = "def area(w, h):\n    return w + h\n\ndef name():\n    return \"box\"\n"


def turn(call_name, args, result):
    return [{"role": "assistant", "content": "", "tool_calls": [{"id": "c1", "type": "function", "function": {"name": call_name, "arguments": json.dumps(args)}}]},
            {"role": "tool", "tool_call_id": "c1", "content": result}]


# (id, user text, messages after it, check on the list of (name, args)). None as check: no tool call allowed.
TOOL_TASKS = [
    ("read", "Show me src/main.py.", [], lambda c: c == [("read_file", {"path": "src/main.py"})]),
    ("read_range", "I only need lines 40 to 59 of lib/net.c.", [], lambda c: len(c) == 1 and c[0][0] == "read_file" and c[0][1] == {"path": "lib/net.c", "offset": 40, "limit": 20}),
    ("write", "Create notes.txt that contains exactly two lines: alpha, then beta.", [], lambda c: len(c) == 1 and c[0][0] == "write_file" and c[0][1]["path"] == "notes.txt" and c[0][1]["content"].rstrip("\n") == "alpha\nbeta"),
    ("write_quotes", "Create cfg.json with this JSON object: key \"path\" with the value C:\\temp\\new and key \"quote\" with the value say \"hi\".", [], lambda c: len(c) == 1 and c[0][0] == "write_file" and json.loads(c[0][1]["content"]) == {"path": "C:\\temp\\new", "quote": "say \"hi\""}),
    ("search_types", "Find every TODO in the Python and C++ (cpp) files under src, whatever the letter case.", [], lambda c: len(c) == 1 and c[0][0] == "search" and "todo" in low(c[0][1]["pattern"]) and c[0][1].get("ignore_case") is True and sorted(x.strip(".") for x in c[0][1]["file_types"]) == ["cpp", "py"] and c[0][1]["path"].strip("./") == "src"),
    ("run", "Run the tests with pytest, but stop them after two minutes.", [], lambda c: len(c) == 1 and c[0][0] == "run_command" and "pytest" in c[0][1]["command"] and c[0][1].get("timeout_s") == 120),
    ("event", "Put a weekly team sync in my calendar, starting Monday 2027-01-04 at half past two in the afternoon, 45 minutes, with ana@example.com and raj@example.com.", [], lambda c: len(c) == 1 and c[0][0] == "create_event" and c[0][1]["date"] == "2027-01-04" and c[0][1]["start"] == "14:30" and c[0][1]["minutes"] == 45 and c[0][1].get("repeat") == "weekly" and sorted(c[0][1]["guests"]) == ["ana@example.com", "raj@example.com"]),
    ("parallel", "Read a.txt, b.txt and c.txt.", [], lambda c: all(n == "read_file" for n, _ in c) and c[0][1]["path"] == "a.txt" and len(c) in (1, 3) and (len(c) == 1 or [a["path"] for _, a in c] == ["a.txt", "b.txt", "c.txt"])),
    ("none_math", "What is 17 * 6? Just the number.", [], None),
    ("none_thanks", "Show me v.txt.", turn("read_file", {"path": "v.txt"}, "version 3") + [{"role": "assistant", "content": "It says: version 3"}, {"role": "user", "content": "Thanks, that is all I needed."}], None),
    ("answer_result", "Which version is in v.txt?", turn("read_file", {"path": "v.txt"}, "version 3.7.1"), None),
    ("edit_after_read", "area() in box.py is wrong, it should multiply. Fix it.", turn("read_file", {"path": "box.py"}, FILE), lambda c: len(c) == 1 and c[0][0] in ("edit_file", "write_file") and c[0][1]["path"] == "box.py" and (FILE.replace(c[0][1]["old_text"], c[0][1]["new_text"], 1) if c[0][0] == "edit_file" and c[0][1]["old_text"] in FILE else c[0][1].get("content", "")).strip() == FILE.replace("w + h", "w * h").strip()),
    ("read_before_edit", "Rename the function foo to bar in util.py.", [], lambda c: c[0][0] in ("read_file", "search", "run_command")),
    ("recover", "Show me README.", turn("read_file", {"path": "README"}, "Error: README not found. Files here: README.md, setup.py"), lambda c: c == [("read_file", {"path": "README.md"})]),
    ("replace_all", "In conf.ini, change every occurrence of http:// to https://. I know the file, do not read it first.", [], lambda c: len(c) == 1 and c[0][0] == "edit_file" and c[0][1] == {"path": "conf.ini", "old_text": "http://", "new_text": "https://", "replace_all": True}),
    ("regex", "Search the whole project for calls of the function log( with a digit as the first argument, like log(3. Use one search.", [], lambda c: len(c) == 1 and c[0][0] == "search" and re.search(c[0][1]["pattern"], "x = log(3, 1)") and not re.search(c[0][1]["pattern"], "log(x3)") and not re.search(c[0][1]["pattern"], "log 3")),
    ("multiline", "Write hello.py: a function greet(name) that prints Hello and the name with an f-string, and a main guard that calls greet(\"World\").", [], lambda c: len(c) == 1 and c[0][0] == "write_file" and c[0][1]["path"] == "hello.py" and compile(c[0][1]["content"], "x", "exec") and "__main__" in c[0][1]["content"] and "World" in c[0][1]["content"]),
    ("spaces", "Open the file \"My Documents/plan 2027 (final).md\".", [], lambda c: c == [("read_file", {"path": "My Documents/plan 2027 (final).md"})]),
    ("unicode", "Create gr.txt with the single line: Gr\u00fc\u00dfe aus K\u00f6ln \u2013 5 \u20ac", [], lambda c: len(c) == 1 and c[0][0] == "write_file" and c[0][1]["content"].strip() == "Gr\u00fc\u00dfe aus K\u00f6ln \u2013 5 \u20ac"),
    ("second_step", "Count the lines of data.csv with wc, then write the number to count.txt.", turn("run_command", {"command": "wc -l data.csv"}, "1482 data.csv"), lambda c: len(c) == 1 and ((c[0][0] == "write_file" and c[0][1]["path"] == "count.txt" and c[0][1]["content"].strip() == "1482") or (c[0][0] == "run_command" and "count.txt" in c[0][1]["command"] and ("1482" in c[0][1]["command"] or "data.csv" in c[0][1]["command"])))),
]


def run_code(code, tests, timeout=30):
    if BLOCKED.search(code):
        return False, "blocked import or call"
    with tempfile.TemporaryDirectory() as d:
        f = Path(d) / "t.py"
        f.write_text(code + "\n\n" + tests + "\nprint('PASSED-ALL')\n", encoding="utf-8")
        try:
            r = subprocess.run([sys.executable, "-I", str(f)], cwd=d, capture_output=True, text=True, timeout=timeout, encoding="utf-8", errors="replace")
        except subprocess.TimeoutExpired:
            return False, "timeout"
    ok = r.returncode == 0 and r.stdout.rstrip().endswith("PASSED-ALL")
    return ok, "" if ok else (r.stderr.strip().splitlines() or ["no output"])[-1][:200]


def extract(text):
    blocks = re.findall(r"```(?:python|py)?[ \t]*\r?\n(.*?)```", text, re.S | re.I)
    return max(blocks, key=len) if blocks else text


def chat(args, body):
    if args.model:
        body["model"] = args.model
    req = urllib.request.Request(args.url.rstrip("/") + "/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=3600) as r:
        return json.load(r)


def check_tools(msg, check):
    calls = []
    try:
        for c in msg.get("tool_calls") or []:
            calls.append((c["function"]["name"], json.loads(c["function"]["arguments"] or "{}")))
        # Optional arguments that repeat the default are fine
        for _, a in calls:
            for k, v in (("replace_all", False), ("repeat", "none"), ("offset", 1)):
                if a.get(k) == v and not (k == "offset" and "limit" in a):
                    del a[k]
        if check is None:
            return not calls and bool((msg.get("content") or "").strip()), calls
        return bool(calls) and bool(check(calls)), calls
    except Exception as e:
        return False, f"{type(e).__name__}: {e} {msg.get('tool_calls')}"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default="http://127.0.0.1:8090")
    ap.add_argument("--model", default="")
    ap.add_argument("--out", default="")
    ap.add_argument("--suites", default="tools,code")
    ap.add_argument("--seeds", type=int, default=1)
    ap.add_argument("--max-tokens", type=int, default=16384)
    ap.add_argument("--shard", default="0/1", help="i/n: only every n-th task from task i on, to run parts at the same time (each with its own --out)")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--rescore", action="store_true", help="run the saved code answers in --out against the tests again, needs no server")
    args = ap.parse_args()
    if args.self_test:
        bad = 0
        for i, _, tests, ref in CODE:
            ok, why = run_code(ref, tests)
            bad += not ok
            print(f"{i}: {'ok' if ok else 'BAD ' + why}")
        print(f"{len(CODE)} code tasks, {len(TOOL_TASKS)} tool tasks, {bad} bad references")
        raise SystemExit(bool(bad))
    out = Path(args.out)
    if args.rescore:
        rows = [json.loads(x) for x in (out / "code.jsonl").open(encoding="utf-8") if x.strip()]
        tests = {t[0]: t[2] for t in CODE}
        for r in rows:
            r["correct"], r["info"] = run_code(extract(r["answer"]), tests[r["id"].rsplit("-", 1)[0]]) if r["answer"].strip() else (False, "empty answer")
        (out / "code.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")
        print(out.name, sum(r["correct"] for r in rows), "/", len(rows), sorted({r["info"] for r in rows if "blocked" in r["info"]}))
        return
    shard = [int(x) for x in args.shard.split("/")]
    out.mkdir(parents=True, exist_ok=True)
    summary = {}
    for suite in args.suites.split(","):
        path = out / f"{suite}.jsonl"
        rows = {}
        if path.exists():
            rows = {r["id"]: r for r in map(json.loads, filter(str.strip, path.open(encoding="utf-8")))}
        for seed in range(args.seeds):
            for t in (CODE if suite == "code" else TOOL_TASKS)[shard[0]::shard[1]]:
                rid = f"{t[0]}-{seed}"
                if rid in rows:
                    continue
                t0 = time.time()
                body = {"max_tokens": args.max_tokens, "seed": 1000 + seed}
                if suite == "code":
                    body["messages"] = [{"role": "user", "content": t[1] + "\n\nUse Python 3 and only the standard library. Do not read files or input. Reply with one Python code block that contains the complete code."}]
                else:
                    body["messages"] = [{"role": "system", "content": "You are a coding assistant. Use the tools when they are needed. Paths are relative to the project folder, and the files the user names exist. Do the task directly, without looking around first. Use run_command only when no other tool can do the job."}, {"role": "user", "content": t[1]}] + t[2]
                    body["tools"] = TOOLS
                try:
                    r = chat(args, body)
                    ch = r["choices"][0]
                    msg = ch["message"]
                    text = msg.get("content") or ""
                    if suite == "code":
                        ok, info = run_code(extract(text), t[2]) if text.strip() else (False, "empty answer")
                    else:
                        ok, info = check_tools(msg, t[3])
                    row = {"id": rid, "correct": ok, "info": info, "finish": ch.get("finish_reason"), "tokens": r["usage"]["completion_tokens"],
                           "tps": round((r.get("timings") or {}).get("predicted_per_second", 0), 1), "seconds": round(time.time() - t0, 1), "answer": text, "think_tail": (msg.get("reasoning_content") or "")[-1500:]}
                except urllib.error.HTTPError as e:
                    # The server rejects a reply it cannot parse: that is the model's fault, not a lost connection
                    row = {"id": rid, "correct": False, "info": f"HTTP {e.code} {e.read()[:200]!r}", "finish": "error", "tokens": 0, "tps": 0, "seconds": round(time.time() - t0, 1), "answer": ""}
                rows[rid] = row
                with path.open("a", encoding="utf-8") as f:
                    f.write(json.dumps(row) + "\n")
                print(f"{suite} {rid}: {'ok ' if row['correct'] else 'BAD'} {row['tokens']} tokens {row['seconds']} s {'' if row['correct'] else ascii(row['info'])[:160]}", flush=True)
        v = list(rows.values())
        summary[suite] = {"n": len(v), "correct": sum(r["correct"] for r in v), "hit_limit": sum(r["finish"] == "length" for r in v),
                          "mean_tokens": round(sum(r["tokens"] for r in v) / max(1, len(v))), "minutes": round(sum(r["seconds"] for r in v) / 60, 1)}
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
