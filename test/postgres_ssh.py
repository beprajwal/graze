import concurrent.futures
import select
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
    # Shorten the idle timeout only in this test's private SSH wrapper.
    (d/'ssh').write_text(f'#!/bin/bash\nexec /usr/bin/ssh -F /dev/null -o UserKnownHostsFile={d}/known -o StrictHostKeyChecking=yes -o IdentitiesOnly=yes -o IdentityAgent=none "${{@/ControlPersist=300/ControlPersist=2}}"\n')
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
    control=next(x for x in (d/'app/sockets').iterdir() if x.is_socket())
    def close():
        if control.is_socket(): graze('down','test')
    cleanup.callback(close)
    assert graze('check','test')['ports']==[one,two]
    print('Managed SSH with two ports running',flush=True)
    other=subprocess.Popen(ssh.split()+['-L',f'127.0.0.1:{ext}:127.0.0.1:{db}','127.0.0.1'])
    cleanup.callback(finish,other)
    wait(ext)
    assert {one,two,ext}.issubset({x['port'] for x in graze('discover')})
    print('Detected both managed ports and independent SSH forward',flush=True)
    for name,p in [('one',one),('two',two),('external',ext)]:
        link=[] if name=='external' else ['test']
        cmd('./graze','connect',name,'-',*link,input=f'postgres://graze:{pw}@127.0.0.1:{p}/postgres')
        assert any('orders' in x['name'] for x in graze('schema',name))
        res=graze('query',name,"select count(*), sum(amount), current_setting('transaction_read_only') from orders")
        assert res['rows']==[['3','130.75','on']] and graze('result',res['id'])['rows']==res['rows']
        print(name, res['rows'],flush=True)
    active=control.stat().st_ino
    graze('up','test')
    assert control.stat().st_ino==active
    # Authentication and SQL errors must leave the shared tunnel alone.
    graze('connect','bad',f'postgres://graze:invalid@127.0.0.1:{one}/postgres','test')
    for args in [('test','bad'),('preview','one','SELECT 1/0')]:
        failed=subprocess.run(['./graze',*args],capture_output=True,timeout=5)
        assert failed.returncode and control.stat().st_ino==active
    # Drop one listener, keeping the OpenSSH master alive. Simulate the
    # pre-login timeout seen after sleep with a loopback server that stalls.
    cmd('ssh','-S',control,'-O','cancel','-L',f'127.0.0.1:{one}:127.0.0.1:{db}','127.0.0.1')
    wait(one,False)
    with socket.socket() as stalled:
        stalled.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
        stalled.bind(('127.0.0.1',one))
        stalled.listen()
        stalled.settimeout(6)
        graze('check','test')
        with concurrent.futures.ThreadPoolExecutor(1) as pool:
            recovery=pool.submit(graze,'test','one')
            conn,_=stalled.accept()
            stalled.close()
            with conn:
                assert recovery.result(timeout=18)['ok']
    assert graze('test','two')['ok']
    print('Recovered from an unresponsive tunnel with a live control socket',flush=True)
    # Simulate OpenSSH exiting independently and leaving an orphan socket.
    cmd('ssh','-S',control,'-O','exit','127.0.0.1')
    wait(one,False)
    with socket.socket(socket.AF_UNIX) as stale:
        stale.bind(str(control))
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        assert all(r['ok'] for r in pool.map(lambda n:graze('test',n),['one','two']))
    print('Concurrent connections recovered a dead SSH master',flush=True)
    # Close after selecting a database without running SQL. Its managed SSH
    # session should expire. Reopen and fetch only that source's schema.
    def window(source, switch=None):
        proc=subprocess.Popen(['./graze','_test'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,bufsize=0)
        try:
            deadline=time.monotonic()+12
            while time.monotonic()<deadline:
                assert select.select([proc.stdout],[],[],3)[0], 'No frame from Graze'
                frame=json.loads(proc.stdout.readline())
                assert not frame['error'],frame['note']
                assert frame['source']==source,(frame['source'],source)
                if not any(i['icon']=='table' and i['label']=='orders' for i in frame['sidebar']):
                    continue
                if not switch:
                    return frame
                item=next(i for i in frame['sidebar'] if i['icon']=='source' and i['label']==switch)
                event=['click',60*16,(item['y']+10)*16,0,'']
                proc.stdin.write((json.dumps(event)+'\n').encode())
                source,switch=switch,None
            raise AssertionError('Schema did not load')
        finally:
            proc.stdin.close()
            proc.wait(timeout=4)
            proc.stdout.close()
    def wait_for_idle():
        # TCP probes would count as traffic and prevent expiry.
        for _ in range(120):
            if not control.exists():
                return
            time.sleep(.05)
        raise AssertionError('Idle SSH master stayed open')
    history=graze('history')
    window('external','one')
    wait_for_idle()
    assert window('one')['total']==0
    assert control.exists() and history==graze('history')
    print('Reopened the selected database after idle SSH expiry without replaying SQL',flush=True)
    graze('query','external','SELECT 42')
    wait_for_idle()
    assert window('external')['total']==1
    assert not control.exists()
    print('Restored a newer agent result without opening unrelated tunnels',flush=True)
    graze('reconnect','test')
    assert graze('test','one')['ok']
    graze('down','test')
    wait(one,False)
    wait(two,False)
    paused=subprocess.run(['./graze','test','one'],capture_output=True,text=True,timeout=5)
    assert paused.returncode and 'graze up test' in paused.stderr and not control.exists()
    assert graze('preview','external','select 1')['rows']==[['1']]
    print('Managed ports closed, independent connection still works')
print('Temporary test database, SSH servers and keys cleaned up')
