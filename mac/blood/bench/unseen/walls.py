# System wallpapers as BGRA pictures the packer was not tuned on. Run in an empty folder, writes h/corpus.
import subprocess,glob,os,sys
from PIL import Image
os.makedirs('h/corpus',exist_ok=True)
fs=[f for f in glob.glob('/System/Library/Desktop Pictures/**/*.heic',recursive=True)+glob.glob('/System/Library/Desktop Pictures/**/*.jpg',recursive=True)+glob.glob('/Library/Desktop Pictures/**/*.*',recursive=True)]
print(len(fs)); fs=sorted(fs)[:: max(1,len(fs)//6)][:6]
for i,f in enumerate(fs):
    subprocess.run(['sips','-s','format','png','--resampleWidth','1920',f,'--out',f'h/corpus/t{i}.png'],capture_output=True)
    if not os.path.exists(f'h/corpus/t{i}.png'): continue
    im=Image.open(f'h/corpus/t{i}.png').convert('RGB').crop((0,0,1920,1008)); r,g,b=im.split(); 
    open(f'h/corpus/wall{i}@1.1920x1008.bgra','wb').write(Image.merge('RGBA',(b,g,r,Image.new('L',im.size,255))).tobytes()); os.remove(f'h/corpus/t{i}.png'); print(f)
