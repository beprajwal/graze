"""Optional loopback smoke test. Run with uv run --with asyncssh test/tunnel.py."""
import asyncio
import json
import os
from pathlib import Path
import socket
import tempfile
import asyncssh


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


async def main(home):
    server_key = asyncssh.generate_private_key('ssh-ed25519')
    client_key = asyncssh.generate_private_key('ssh-ed25519')
    ssh_port, dest, one, two = free_port(), free_port(), free_port(), free_port()

    class Jump(asyncssh.SSHServer):
        def public_key_auth_supported(self):
            return True

        def validate_public_key(self, username, key):
            return key == client_key.convert_to_public()

        def connection_requested(self, host, port, *args):
            return host == '127.0.0.1' and port == dest

        def session_requested(self):
            return False

    async def echo(reader, writer):
        writer.write(await reader.readline())
        await writer.drain()
        writer.close()

    key_path = home / 'identity'
    key_path.write_bytes(client_key.export_private_key())
    key_path.chmod(0o600)
    (home / 'known_hosts').write_bytes(f'[127.0.0.1]:{ssh_port} '.encode()+server_key.export_public_key())
    # Keep OpenSSH's trust file and client configuration entirely local to the fixture.
    wrapper = home / 'ssh'
    wrapper.write_text(f'#!/bin/sh\nexec /usr/bin/ssh -F /dev/null -o IdentitiesOnly=yes -o UserKnownHostsFile={home}/known_hosts "$@"\n')
    wrapper.chmod(0o700)

    async def cli(*args):
        env = dict(os.environ, GRAZE_HOME=str(home), PATH=str(home)+':'+os.environ['PATH'])
        child = await asyncio.create_subprocess_exec('./graze', *args, env=env, stdout=asyncio.subprocess.PIPE)
        stdout, _ = await child.communicate()
        assert child.returncode == 0, args
        return json.loads(stdout)

    async with await asyncio.start_server(echo, '127.0.0.1', dest), await asyncssh.create_server(
            Jump, '127.0.0.1', ssh_port, server_host_keys=[server_key]):
        await cli('forward', 'lab', f'ssh -i {key_path} -p {ssh_port} -N -L {one}:127.0.0.1:{dest} -L {two}:127.0.0.1:{dest} lab@127.0.0.1')
        await cli('up', 'lab')
        try:
            await cli('check', 'lab')
            for port in (one, two):
                reader, writer = await asyncio.open_connection('127.0.0.1', port)
                writer.write(b'forward test\n')
                assert await reader.readline() == b'forward test\n'
                writer.close()
            assert {one, two}.issubset({item['port'] for item in await cli('discover')})
        finally:
            await cli('down', 'lab')
        print('SSH forwarding, discovery and teardown passed')


with tempfile.TemporaryDirectory(dir='/private/tmp') as tmp:
    asyncio.run(asyncio.wait_for(main(Path(tmp)), timeout=35))
