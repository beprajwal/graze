"""Render actual native windows with isolated synthetic data."""
from pathlib import Path
import os
import subprocess
import tempfile
from fixture import seed,SQL

dest=Path('.build/shots')
dest.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory() as home:
    os.environ['GRAZE_HOME']=home
    seed(home)
    for theme in ['blood','mocha','mint','latte']:
        subprocess.check_call(['./graze','theme',theme])
        subprocess.check_call(['./graze','shot',str(dest/(theme+'.png'))],timeout=12)
    subprocess.check_output(['./graze','query','sample','-- review\n'*12+SQL])
    os.environ['GRAZE_SMOKE']='1'
    subprocess.check_call(['./graze','shot',str(dest/'selection.png')],timeout=12)
