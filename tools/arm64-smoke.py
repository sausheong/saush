"""Run with uv run --with asyncssh python tools/arm64-smoke.py DEVICE APP.
Use a disposable simulator. No production credentials or remote hosts required.
"""
import asyncio, asyncssh, plistlib, subprocess, sys, tempfile, time, uuid
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer
import json, threading, os

turns = int(os.environ.get("HAND_TOOLS", "0"))

class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream" if req.get("stream") else "application/json")
        self.end_headers()
        message = dict(role="assistant", content="HAND_OK")
        n = self.server.requests
        self.server.requests += 1
        if n and self.server.arch in json.dumps(req["messages"][-1]):
            self.server.results += 1
        finish_reason = "stop"
        if n < turns:
            finish_reason = "tool_calls"
            tool = dict(id=f"call_{n}",type="function",function=dict(
                name="bash",arguments=json.dumps(dict(command="uname -m"))))
            if req.get("stream"):
                tool["index"] = 0
            message = dict(role="assistant",tool_calls=[tool])
        if req.get("stream"):
            for delta, finish in [(message, None), ({}, finish_reason)]:
                event = dict(id="lab", object="chat.completion.chunk", model="fixture",
                             choices=[dict(index=0, delta=delta, finish_reason=finish)])
                self.wfile.write(("data: "+json.dumps(event)+"\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            self.wfile.write(json.dumps(dict(id="lab", object="chat.completion", model="fixture",
                choices=[dict(index=0, message=message, finish_reason=finish_reason)])).encode())


device, app = sys.argv[1:]
bundle = plistlib.loads((Path(app) / 'Info.plist').read_bytes())['CFBundleIdentifier']
assert bundle == 'com.sausheong.saush'
base = Path.home()/f'Library/Developer/CoreSimulator/Devices/{device}/data/Containers/Shared/AppGroup'
def sim(*args):
    subprocess.run(['xcrun','simctl',args[0],device,*args[1:]],check=True)
identity = asyncssh.generate_private_key('ssh-ed25519')
class Server(asyncssh.SSHServer):
    def begin_auth(self, username): return True
    def public_key_auth_supported(self): return True
    def validate_public_key(self, username, key):
        return key.public_data == identity.public_data
class Files(asyncssh.SFTPServer):
    # OpenSSH scp checks the subsystem exit status on disconnect.
    def exit(self):
        self.channel.exit(0)
def reply(proc):
    proc.stdout.write('SSH_OK\n')
    proc.exit(0)
async def main():
    http = HTTPServer(("127.0.0.1",0),Fixture)
    http.requests = http.results = 0
    http.arch = "aarch64"
    threading.Thread(target=http.serve_forever,daemon=True).start()
    sim('install',app)
    with tempfile.TemporaryDirectory() as d:
        data = b'saush64\n'*32768
        (Path(d)/'sample').write_bytes(data)
        async with asyncssh.listen('127.0.0.1',0,server_factory=Server,
              server_host_keys=[asyncssh.generate_private_key('ssh-ed25519')],
              process_factory=reply) as command_server, asyncssh.listen('127.0.0.1',0,server_factory=Server,
              server_host_keys=[asyncssh.generate_private_key('ssh-ed25519')],
              sftp_factory=lambda c:Files(c,chroot=d)) as server:
            tag = 'lab-'+uuid.uuid4().hex
            cmd = f"""export HOME=/root PATH=/usr/bin:/bin:/usr/sbin:/sbin GOMAXPROCS=1 GODEBUG=asyncpreemptoff=1
cd /root
mkdir -p /tmp/{tag}
exec >/tmp/{tag}/log 2>&1
uname -m
cat /etc/debian_version
dpkg --audit >/tmp/{tag}/audit && test ! -s /tmp/{tag}/audit && echo AUDIT_OK
touch /tmp/{tag}/Case /tmp/{tag}/case && test ! /tmp/{tag}/Case -ef /tmp/{tag}/case && echo CASE_OK
(umask 077; cat >/tmp/{tag}/identity <<'KEY'
{identity.export_private_key().decode().strip()}
KEY
)
git --version
ssh -V
mkdir -p /tmp/{tag}/bin
cat >/tmp/{tag}/bin/ssh <<'END'
#!/bin/sh
exec /usr/bin/ssh -i /tmp/{tag}/identity -o IdentitiesOnly=yes -o HostName=127.0.0.1 -o Port={server.get_port()} -o UserKnownHostsFile=/tmp/{tag}/hosts -o StrictHostKeyChecking=accept-new "$@"
END
chmod 700 /tmp/{tag}/bin/ssh
export PATH=/tmp/{tag}/bin:$PATH
echo ready
: >/tmp/{tag}/start
/usr/bin/ssh -i /tmp/{tag}/identity -o IdentitiesOnly=yes -o UserKnownHostsFile=/tmp/{tag}/hosts -o StrictHostKeyChecking=accept-new -p {command_server.get_port()} 127.0.0.1 true
: >/tmp/{tag}/ssh-done
echo transfer
echo "get sample /tmp/{tag}/copy" | sftp -b - -S /tmp/{tag}/bin/ssh demo; echo sftp=$?
: >/tmp/{tag}/sftp-done
printf 'q\\n' | /opt/saush-hand/sftp-browser demo
echo browser=$?
hand --version
echo hand=$?
mkdir -p /tmp/{tag}/project
cd /tmp/{tag}/project
hand --model local/fixture --base-url http://127.0.0.1:{http.server_port}/v1 -p "reply with HAND_OK" </dev/null
echo model=$?
scp -v -S /tmp/{tag}/bin/ssh demo:sample /tmp/{tag}/scp-copy 2>/tmp/{tag}/scp-log
echo scp=$?
: >/tmp/{tag}/end
echo finished
rm -f /tmp/{tag}/identity
exec /bin/sh -i"""
            def quote(x): return '"'+x.replace('\\','\\\\').replace('"','\\"')+'"'
            arg='('+','.join(map(quote,['/bin/sh','-c',cmd]))+')'
            t=time.monotonic()
            subprocess.run(['xcrun','simctl','launch','--terminate-running-process',device,bundle,'-Init Command',arg],check=True)
            prev=''
            while time.monotonic()-t<120:
                await asyncio.sleep(.05)
                log=next(base.glob(f'*/roots/*/data/tmp/{tag}/log'),None)
                if not log: continue
                s=log.read_text(errors='replace')
                if s!=prev:
                    print(round(time.monotonic()-t,3),s[len(prev):][:700],flush=True)
                    prev=s
                if 'finished' in s:
                    marks = [log.with_name(name).stat().st_mtime_ns for name in ('start','ssh-done','sftp-done','end')]
                    print("ms ssh, sftp, full suite after setup", (marks[1]-marks[0])/1e6, (marks[2]-marks[1])/1e6, (marks[3]-marks[0])/1e6)
                    print("Hand requests",http.requests, "architecture results",http.results)
                    assert 'AUDIT_OK' in s and 'CASE_OK' in s
                    assert http.results == turns
                    assert http.requests == turns+1
                    assert all(x in s for x in ['SSH_OK','sftp=0','sample','browser=0','v0.3.4','hand=0','HAND_OK','model=0','scp=0'])
                    assert log.with_name('copy').read_bytes()==log.with_name('scp-copy').read_bytes()==data
                    assert 'ERROR:' not in s
                    assert 'aarch64' in s
                    return
            raise TimeoutError(tag)
asyncio.run(main())
