import tempfile, os, json, socket, subprocess, time, secrets, contextlib
from pathlib import Path
def cmd(*args, **opts):
    return subprocess.check_output(args, text=True, timeout=20, **opts).strip()
def graze(*args):
    return json.loads(cmd('./graze',*args))
def port():
    with socket.socket() as s:
        s.bind(('127.0.0.1',0))
        return s.getsockname()[1]
def wait(p, running=True):
    for _ in range(60):
        with socket.socket() as s:
            if (s.connect_ex(('127.0.0.1',p))==0)==running: return
        time.sleep(.05)
    raise Exception('Port state did not change')
os.umask(0o077)
with tempfile.TemporaryDirectory(prefix='gz-',dir='/private/tmp' if os.name=='posix' and Path('/private/tmp').exists() else '/tmp') as tmp, contextlib.ExitStack() as cleanup:
    d=Path(tmp)
    os.environ['GRAZE_HOME']=tmp+'/app'
    db,ss,one,two,ext=port(),port(),port(),port(),port()
    assert len({db,ss,one,two,ext})==5
    pw=secrets.token_hex(18)
    (d/'pw').write_text(pw+'\n')
    cmd('initdb','-D',d/'db','-U','graze','--auth-host=scram-sha-256','--auth-local=trust','--pwfile='+tmp+'/pw','--locale=C','-E','UTF8')
    cmd('pg_ctl','-D',d/'db','-l',d/'pg.log','-o',f'-p {db} -k {tmp} -h 127.0.0.1','-w','start')
    cleanup.callback(cmd,'pg_ctl','-D',d/'db','-m','fast','-w','stop')
    cmd('psql','-X','-U','graze','-d','postgres','-h',tmp,'-p',str(db),'-v','ON_ERROR_STOP=1','-c',"CREATE TABLE orders(id bigint, amount numeric); INSERT INTO orders VALUES (1,14.50),(2,16.25),(3,100);")
    print('Local PostgreSQL ready',flush=True)
    for key in ['host','client']:
        cmd('/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-f',d/key)
    (d/'known').write_text(f'[127.0.0.1]:{ss} '+(d/'host.pub').read_text())
    auth=Path(cleanup.enter_context(tempfile.TemporaryDirectory(dir=Path.cwd()/'.build')))/'authorized'
    auth.write_bytes((d/'client.pub').read_bytes())
    (d/'server').write_text(f'''Port {ss}
ListenAddress 127.0.0.1
HostKey {d}/host
PidFile {d}/sshd.pid
AuthorizedKeysFile {auth}
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
MaxSessions 0
AllowTcpForwarding local
PermitOpen 127.0.0.1:{db}
''')
    (d/'ssh').write_text(f'#!/bin/sh\nexec /usr/bin/ssh -F /dev/null -o UserKnownHostsFile={d}/known -o StrictHostKeyChecking=yes -o IdentitiesOnly=yes -o IdentityAgent=none "$@"\n')
    (d/'ssh').chmod(0o700)
    os.environ['PATH']=tmp+':'+os.environ['PATH']
    daemon=subprocess.Popen(['/usr/sbin/sshd','-D','-e','-f',d/'server'])
    def finish(proc):
        proc.terminate()
        proc.wait(timeout=5)
    cleanup.callback(finish,daemon)
    wait(ss)
    ssh=f'ssh -N -i {d}/client -p {ss}'
    graze('forward','test',f'{ssh} -L {one}:127.0.0.1:{db} -L {two}:127.0.0.1:{db} 127.0.0.1')
    graze('up','test')
    def close():
        if list((d/'app/sockets').iterdir()): graze('down','test')
    cleanup.callback(close)
    assert graze('check','test')['ports']==[one,two]
    print('Managed SSH with two ports running',flush=True)
    other=subprocess.Popen(ssh.split()+['-L',f'127.0.0.1:{ext}:127.0.0.1:{db}','127.0.0.1'])
    cleanup.callback(finish,other)
    wait(ext)
    assert {one,two,ext}.issubset({x['port'] for x in graze('discover')})
    print('Detected both managed ports and independent SSH forward',flush=True)
    for name,p in [('one',one),('two',two),('external',ext)]:
        cmd('./graze','connect',name,'-',input=f'postgres://graze:{pw}@127.0.0.1:{p}/postgres')
        assert any('orders' in x['name'] for x in graze('schema',name))
        res=graze('query',name,"select count(*), sum(amount), current_setting('transaction_read_only') from orders")
        assert res['rows']==[['3','130.75','on']] and graze('result',res['id'])['rows']==res['rows']
        print(name, res['rows'],flush=True)
    graze('down','test')
    wait(one,False)
    wait(two,False)
    assert graze('preview','external','select 1')['rows']==[['1']]
    print('Managed ports closed, independent connection still works')
print('Temporary test database, SSH servers and keys cleaned up')
