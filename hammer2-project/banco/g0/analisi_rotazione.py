import sys, re, collections
righe=open(sys.argv[1]).read().split('\n')
for d in sorted(set(re.findall(r'PRENOTA dev=([0-9a-f]+)', '\n'.join(righe)))):
    ev=[]
    for l in righe:
        m=re.match(r'(\d+) (PRENOTA|INTESTAZIONE|SCRIVE) dev=([0-9a-f]+) (.*)', l)
        if m and m.group(3)==d: ev.append((int(m.group(1)), m.group(2), m.group(4)))
    ev.sort(key=lambda e:e[0])
    avanz=0; per_int=[]; scritte=set(); n=0
    for t,k,r in ev:
        if k=='PRENOTA': avanz+=1; n+=1
        elif k=='SCRIVE':
            b=int(re.search(r'blocco (\d+)',r).group(1))
            if 1<=b<41 and (b-1)%5==0: scritte.add(b)
        elif k=='INTESTAZIONE':
            per_int.append((avanz,len(scritte))); avanz=0; scritte=set()
    w=[a for a,_ in per_int]
    mx=max((sum(w[i:i+4]) for i in range(max(1,len(w)-3))), default=0)
    print(f'dev {d}: intestazioni {len(per_int)}, prenotazioni foglia 0 {n}')
    print('   prenotazioni per intestazione:', dict(sorted(collections.Counter(w).items())))
    print('   copie-foglia scritte fra due intestazioni:', dict(sorted(collections.Counter(s for _,s in per_int).items())))
    print('   MASSIMO in 4 intestazioni consecutive:', mx)
