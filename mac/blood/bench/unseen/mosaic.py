import glob,subprocess,os,random
from PIL import Image
random.seed(5)
def mosaic(fs,name,cell):
    im=Image.new('RGB',(1920,1008)); k=0; random.shuffle(fs)
    for f in fs:
        if k>=(1920//cell)*(1008//cell+1): break
        subprocess.run(['sips','-s','format','png',f,'--out','h/t.png'],capture_output=True)
        try: a=Image.open('h/t.png').convert('RGB')
        except Exception: continue
        s=cell/min(a.size); a=a.resize((round(a.width*s)+1,round(a.height*s)+1),Image.LANCZOS) if s<1 else a
        im.paste(a.crop((0,0,cell,cell)),((k%(1920//cell))*cell,k//(1920//cell)*cell)); k+=1; os.remove('h/t.png')
    r,g,b=im.split(); open(f'h/corpus/{name}@1.1920x1008.bgra','wb').write(Image.merge('RGBA',(b,g,r,Image.new('L',im.size,255))).tobytes()); print(name,k)
mosaic(glob.glob('/Library/User Pictures/**/*.*',recursive=True),'userpics',240)
mosaic(glob.glob('/System/Library/Desktop Pictures/.thumbnails/*'),'scenes',240)
