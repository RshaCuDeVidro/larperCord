import zlib,sys
def pdf(objs,trail=b""):
    o=b"%PDF-1.7\n";pos=[]
    for i,x in enumerate(objs,1):
        pos.append(len(o)); o+=b"%d 0 obj\n"%i+x+b"\nendobj\n"
    x=len(o); o+=b"xref\n0 %d\n0000000000 65535 f \n"%(len(objs)+1)+b"".join(b"%010d 00000 n \n"%p for p in pos)
    return o+b"trailer\n<</Size %d/Root 1 0 R%s>>\nstartxref\n%d\n%%%%EOF"%(len(objs)+1,trail,x)
def st(d,e=b""): 
    z=zlib.compress(d); return b"<</Length %d/Filter/FlateDecode%s>>\nstream\n"%(len(z),e)+z+b"\nendstream"
def doc(n,mb=b"[0 0 595 842]",cont=None,cat=b""):
    kids=b" ".join(b"%d 0 R"%(4+2*i) for i in range(n))
    o=[b"<</Type/Catalog/Pages 2 0 R%s>>"%cat,b"<</Type/Pages/Kids[%s]/Count %d>>"%(kids,n),b"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
    for i in range(n):
        o+=[b"<</Type/Page/Parent 2 0 R/MediaBox%s/Resources<</Font<</F1 3 0 R>>>>/Contents %d 0 R>>"%(mb,5+2*i),st(cont or b"BT /F1 40 Tf 60 700 Td (Pagina %d ola) Tj ET 1 0 0 rg 60 400 200 100 re f"%(i+1))]
    return pdf(o)
open("bom.pdf","wb").write(doc(3))
open("gigante.pdf","wb").write(doc(1,b"[0 0 9999999 9999999]"))
open("laco.pdf","wb").write(doc(1,cont=b"q 1 0 0 1 1 1 cm 0 0 500 500 re f Q\n"*3000000))
open("js.pdf","wb").write(doc(1,cat=b"/OpenAction<</S/JavaScript/JS(app.launchURL\\('http://x'\\))>>/AA<</WC<</S/Launch/F(/bin/sh)>>>>"))
open("mil.pdf","wb").write(doc(5000))
