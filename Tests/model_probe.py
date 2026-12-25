"""Bound cold model startup in a virtualized macOS test. Print only timing and symbol counts."""
import subprocess, sys, time, collections, re
p=subprocess.Popen(sys.argv[1:],stdout=None,stderr=None)
began=time.monotonic()
last=0
try:
    while p.poll() is None:
        try:
            p.wait(60)
            break
        except subprocess.TimeoutExpired:
            pass
        elapsed=time.monotonic()-began
        status=subprocess.run(['ps','-p',str(p.pid),'-o','%cpu=,rss=,time='],text=True,capture_output=True)
        print('probe',round(elapsed),'s CPU% RSS CPU-time',status.stdout.strip(),flush=True)
        if elapsed-last>=110:
            last=elapsed
            try:
                report=subprocess.run(['/usr/bin/sample',str(p.pid),'2','10'],text=True,errors='replace',
                                      capture_output=True,timeout=18)
                text=report.stdout.split('Binary Images:')[0]
                # A hang in a hosted VM may be in Core ML graph specialization or a dispatch wait.
                symbols=collections.Counter(re.findall(r'\(in ([A-Za-z0-9_.\-]+)\)',text))
                print('Sampled libraries',symbols.most_common(10),flush=True)
                stack=set()
                for row in text.splitlines():
                    if '(in voice-test)' in row or '(in CoreML)' in row or '(in libBNNS.dylib)' in row:
                        method=row.split('(in ')[0].split()[-1][:150]
                        if re.fullmatch('[a-zA-Z0-9_.:$<>?,()\\-]+',method):stack.add(method)
                print('Active functions', sorted(stack)[:22],flush=True)
            except (subprocess.SubprocessError,OSError):
                print('Process sample unavailable',flush=True)
        if elapsed>740:
            raise RuntimeError('Core ML test exceeded twelve minutes on the host')
    if p.returncode:raise SystemExit(p.returncode)
finally:
    if p.poll() is None:
        p.terminate()
        try:p.wait(8)
        except subprocess.TimeoutExpired:p.kill();p.wait()

