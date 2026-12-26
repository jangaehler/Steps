# Erzeugt HealthKitManager/Nutrition/bls.tsv aus BLS_4_0_Daten_2025_DE.xlsx (https://www.blsdb.de/download, CC BY 4.0).
# Aufruf: python3 Tools/bls_extract.py <xlsx> <tsv>
import zipfile,sys,re,html
z=zipfile.ZipFile(sys.argv[1])
ss=[html.unescape(''.join(re.findall(r'<t[^>]*>([^<]*)</t>',m))) for m in re.findall(r'<si>(.*?)</si>',z.read('xl/sharedStrings.xml').decode(),re.S)]
want=['A','B','G','M','P','S']; cell=re.compile(r'<c r="([A-Z]+)\d+"([^>]*?)(?:/>|>(.*?)</c>)',re.S)
out=[];missing=0;bad=set()
for i,r in enumerate(z.read('xl/worksheets/sheet1.xml').decode().split('<row ')[1:]):
    d={}
    for m in cell.finditer(r):
        if m[1] in want:
            v=re.search(r'<v>([^<]*)</v>',m[3] or ''); t=v[1] if v else ''
            d[m[1]]=ss[int(t)] if 't="s"' in m[2] and t else t
        if m[1]=='S': break
    row=[d.get(c,'').strip() for c in want]
    if i==0: print(row); continue
    for k in range(2,6):
        if row[k] in ('<LOQ','<LOD','TR','<LOD or <LOQ'): row[k]='0'  # Spuren
        try: row[k]=f'{float(row[k]):g}'
        except ValueError: bad.add(row[k]); row[k]=''; missing+=1
    if row[0]: out.append('\t'.join(re.sub(r'[\t\n]',' ',x) for x in row))
open(sys.argv[2],'w').write('\n'.join(out)+'\n'); print(len(out),'rows; missing',missing,bad)
