"""Exercise the real editor, CLI, agent socket and controller without a display."""
import json
import hashlib
import socket
import os
import queue
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from fixture import seed


def cli(*args):
    return json.loads(subprocess.check_output(['./graze',*args],timeout=6))


def rejects(*args):
    r=subprocess.run(['./graze',*args],capture_output=True,timeout=6)
    assert r.returncode and 'error' in json.loads(r.stderr),args


def check_aws(home):
    profile=['example','us-east-1','team/reports','password']
    cli('connect','remote','postgres://reader@127.0.0.1:15432/reports?sslmode=require')
    rejects('aws','remote',*profile)
    rejects('aws','remote',*profile,'missing')
    cli('forward','jump','ssh -L15432:reports:5432 jump')
    rejects('connect','remote','postgres://reader@127.0.0.1:15431/reports','jump')
    rejects('connect','remote','postgres://reader@db.example:15432/reports','jump')
    cli('aws','remote',*profile,'jump')
    cli('down','jump')
    assert 'Start the saved forward' in subprocess.run(
        ['./graze','test','remote'],capture_output=True,text=True).stderr
    cli('connect','remote','postgresql://reader@reports.example/reports?sslmode=verify-full')
    rejects('aws','remote','--debug',*profile[1:])
    cli('aws','remote',*profile)
    # Exercise failure paths without invoking a real provider or database.
    mock=Path(home)/'aws'
    env=dict(os.environ,PATH=home+os.pathsep+os.environ['PATH'])
    for output,error in [('echo sensitive-value >&2; exit 1','lookup failed'),
                         ('echo sensitive-value','JSON password field'),
                         ("""echo '{"other":"sensitive-value"}'""",'JSON password field')]:
        mock.write_text('#!/bin/sh\n'+output+'\n')
        mock.chmod(0o700)
        r=subprocess.run(['./graze','test','remote'],env=env,capture_output=True,text=True,timeout=5)
        assert r.returncode and error in r.stderr and 'sensitive-value' not in r.stdout+r.stderr,r
    assert 'sensitive-value' not in (Path(home)/'connections/remote.json').read_text()
    path=Path(home)/'sockets'/hashlib.sha256(b'jump').hexdigest()[:12]
    path.write_text('preserve me')
    rejects('up','jump')
    assert path.read_text()=='preserve me'
    path.unlink()
    with socket.socket(socket.AF_UNIX) as stale:
        stale.bind(str(path))
    rejects('check','jump')
    assert not path.exists()
    cli('down','jump')
    cli('forget','connections','remote')
    cli('forget','forwards','jump')


def check(home):
    assert cli('list')['connections']==[]
    env=dict(os.environ,HOME=home,CODEX_HOME=home+'/.codex')
    doc=subprocess.check_output(['./graze','skill'],env=env)
    for target in ['codex','agents','claude']:
        install=['./graze','skill','install',target]
        dest=Path(subprocess.check_output(install,env=env,text=True).strip())
        assert dest==Path(home)/('.'+target)/'skills/graze'
        assert (dest/'SKILL.md').read_bytes()==doc
        assert (dest/'agents/openai.yaml').is_file()
        subprocess.check_output(install,env=env)
        (dest/'SKILL.md').write_text('custom')
        assert subprocess.run(install,env=env,capture_output=True).returncode
        assert (dest/'SKILL.md').read_text()=='custom'
    check_aws(home)
    seed(home)
    assert cli('test','sample')['ok']
    assert cli('describe','sample','orders')[0]['kind']=='integer'
    assert cli('preview','sample','select 9007199254740993 as a, null as a')[ 'rows']==[['9007199254740993',None]]
    for bad in ['delete from orders','pragma query_only=OFF','select 1;select 2',"attach database ':memory:' as test"]:
        rejects('preview','sample',bad)
    assert cli('preview','sample','select a.id from orders a cross join orders b')['more']
    assert len(cli('history'))==1
    assert cli('forward','lab','ssh -N -L 15432:a:1 -L15433:b:2 me@jump')['ports']==[15432,15433]
    for option in ['-oProxyCommand=x','-L0.0.0.0:100:a:5','; exit','-L 1234:a:1']:
        rejects('forward','bad','ssh -L1234:a:1 '+option+' jump')
    sql=''.join('-- line %s\n'%i for i in range(1,100))+"select id,customer,status from orders order by id"
    data=cli('query','sample',sql)
    assert cli('result',data['id'])['rows']==data['rows']
    assert (Path(home)/'runs'/(data['id']+'.json')).stat().st_mode & 0o777 == 0o600
    assert subprocess.check_output(['./graze','export','csv']).startswith(b'id,customer,status\r\n')
    proc=subprocess.Popen(['./graze','_test'],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
    frames=queue.Queue()
    def read():
        for line in proc.stdout:
            frames.put(json.loads(line))
    threading.Thread(target=read,daemon=True).start()
    def wait(pred):
        last=None
        try:
            while True:
                last=frames.get(timeout=4)
                if pred(last):
                    return last
        except queue.Empty:
            if last:
                print({k:last[k] for k in ['note','row','mode','line','position','editorFirst','caption','filter','prompt','choices']})
            raise
    def send(kind,a=0,b=0,m=0,text=''):
        proc.stdin.write((json.dumps([kind,a,b,m,text])+'\n').encode())
        proc.stdin.flush()
    def key(k,m=0):
        send('key',ord(k) if isinstance(k,str) else k,0,m)
    def point(kind,x,y,m=0):
        send(kind,x*16,y*16,m)
    def command(name):
        key('k',1)
        wait(lambda f:f['caption']=='Commands')
        for c in name:
            key(c)
        key(13)
    try:
        frame=wait(lambda f:f['total']==360)
        ctrl=8 if os.uname().sysname=='Darwin' else 1
        height=len(frame['rows'])
        half,page=height//2,height-2
        def grid(row, top):
            f=wait(lambda f:f['row']==row and f['top']==top and f['focus']=='grid')
            assert f['rows'][0]['num']==top+1 and not f['copy']
        key('d',ctrl);grid(half+1,half)
        key('u',ctrl);grid(1,0)
        key('f',ctrl);grid(page+1,page)
        key('f',ctrl);grid(2*page+1,2*page)
        key('z');key('z');grid(2*page+1,2*page-half)
        key('e',ctrl);grid(2*page+1,2*page-half+1)
        key('y',ctrl);grid(2*page+1,2*page-half)
        key('z');key('b');grid(2*page+1,2*page-height+1)
        key('z');key('t');grid(2*page+1,2*page)
        key('b',ctrl);grid(page+1,page)
        key('g',2);grid(360,360-height)
        key('g');key('g');grid(1,0)
        key(9)
        wait(lambda f:f['focus']=='rail')
        key('f',ctrl)
        wait(lambda f:any(i['focused'] and i['icon']=='result' for i in f['sidebar']))
        key('g');key('g')
        wait(lambda f:any(i['focused'] and i['icon']=='source' for i in f['sidebar']))
        key(27);grid(1,0)
        command('Reconnect forward')
        wait(lambda f:f['caption']=='Reconnect forward')
        key(27)
        wait(lambda f:not f['caption'])
        send('wheel',0,-640,0,'8000,1920')
        assert wait(lambda f:f['editorFirst']==2)['row']==1
        key('e')
        key('g',2)
        assert wait(lambda f:f['line']==100)['editorFirst']==95
        key('g');time.sleep(.04);key('g')
        wait(lambda f:f['line']==1)
        key('f',ctrl)
        wait(lambda f:f['editorFirst']>0 and f['line']>1)
        key('b',ctrl)
        wait(lambda f:f['editorFirst']==0)
        key('g');key('g')
        wait(lambda f:f['line']==1)
        key('d',ctrl)
        wait(lambda f:f['editorFirst']==2)
        key('u',ctrl)
        wait(lambda f:f['editorFirst']==0)
        for k in '42G':
            key(k)
        wait(lambda f:f['line']==42)
        for m,n in [('zt',41),('zz',39),('zb',37)]:
            key(m[0]);time.sleep(.03);key(m[1])
            wait(lambda f:f['editorFirst']==n and f['line']==42)
        key('e',ctrl)
        wait(lambda f:f['editorFirst']==38)
        key('y',ctrl)
        wait(lambda f:f['editorFirst']==37)
        key(27)
        point('grab',580,186);point('drag',580,286);point('release',580,286)
        f=wait(lambda f:f['divider']==286 and not f['dragging'] and f['editorLines']==10)
        assert len(f['rows'])==16
        x=290+f['columns'][0]['width']
        point('click',x,440);point('select',290,380);point('selected',290,380)
        f=wait(lambda f:f['position']=='3 × 2 selected')
        assert sum(c['selected'] for r in f['rows'] for c in r['cells'])==6
        assert cli('selection')['rows']==[row[:2] for row in data['rows'][:3]]
        key('c',1)
        assert wait(lambda f:f['copy'])['copy']=='\n'.join('\t'.join(row[:2]) for row in data['rows'][:3])
        key(27);key(63235,2);key(63233,2)
        wait(lambda f:f['position']=='2 × 2 selected')
        cli('query','sample','select 1 as incoming')
        assert wait(lambda f:f['note'].startswith('New result'))['total']==360
        key(27);key('t');key(63233)
        wait(lambda f:f['theme']['label']=='Catppuccin Mocha')
        key(13)
        wait(lambda f:f['caption']=='' and f['theme']['label']=='Catppuccin Mocha')
        assert cli('theme')['active']=='mocha'
        key('?')
        wait(lambda f:f['panel']=='Keyboard shortcuts')
        key(27)
        command('Browse table')
        wait(lambda f:f['caption']=='Browse table')
        key('o');key('r');key(13)
        wait(lambda f:f['title']=='orders' and not f['busy'])
        key('/');key('L');key('o');key('n');key(13)
        wait(lambda f:f['total']==30 and not f['busy'])
        key('s')
        wait(lambda f:f['columns'][0]['name'].endswith('↑'))
        key('e');key('c');key('c');key('s');key('e')
        wait(lambda f:f['mode']=='INSERT' and 'SELECT' in f['note'])
        key(9)
        wait(lambda f:f['lines'][0]['tokens'][0]['text']=='SELECT' and f['dirty'])
        time.sleep(.4)
        assert list((Path(home)/'drafts').glob('*.json'))
        command('New query')
        wait(lambda f:f['mode']=='INSERT' and f['editorTotal']==1)
        command('Recover draft')
        wait(lambda f:f['caption']=='Recover draft')
        key(13)
        wait(lambda f:f['dirty'] and f['lines'][0]['tokens'] and f['lines'][0]['tokens'][0]['text']=='SELECT')
    finally:
        proc.stdin.close()
        try: proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
    assert proc.returncode==0
    assert cli('windows')==[]
    print('Passed database, CLI, SSH parsing, editor, grid, table paging controls, themes, agent selection and draft checks')


with tempfile.TemporaryDirectory() as home:
    # An unconfigured launch creates an empty workspace under the user's home.
    env=dict(os.environ,HOME=home)
    env.pop('GRAZE_HOME',None)
    empty=json.loads(subprocess.check_output(['./graze','list'],env=env))
    assert empty==dict(connections=[],scripts=[],forwards=[])
    assert (Path(home)/'.graze'/'connections').is_dir()
    os.environ['GRAZE_HOME']=home
    check(home)
