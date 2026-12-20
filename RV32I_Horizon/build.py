import os, sys, struct, tempfile, shutil
from pathlib import Path
base=Path(__file__).resolve().parent
sys.path.insert(0,str(base.parent/'RV32I_OS/Tools'))
import build as sdk
sdk.BIN=sdk.tools(os.getenv("RISCV_GCC",r"C:\Apps\Work\RISCV_gcc\xpack-riscv-none-elf-gcc-15.2.0-1"))
with tempfile.TemporaryDirectory(dir=base) as tmp:
    sdk.ROOT=Path(tmp)
    sdk.OUT=sdk.ROOT/'Build'
    (sdk.OUT/'tmp').mkdir(parents=True)
    shutil.copytree(base.parent/'RV32I_OS/UserLib',sdk.ROOT/'UserLib')
    sdk.build_library()
    for name in ('race','traffic','events'):
        shutil.copy(base/(name+'.c'),sdk.ROOT)
        sdk.compile_image(name,sources=[name+'.c'])
        if (sdk.OUT/(name+'.rvp')).stat().st_size!=4104:
            raise RuntimeError('Expected single-page RV5P image')
    for name in ('race','traffic','events'):
        shutil.copy(sdk.OUT/(name+'.rvp'),base)
