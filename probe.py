"""Runs chosen scenes of enforce.py: probe.py CORE-BUILD SCENES SECONDS"""
import pathlib
import sys
src = pathlib.Path('core/test/enforce.py').read_text()
built, names, seconds = sys.argv[1:4]
sys.argv = ['enforce.py', *(f'{built}/{n}' for n in ('vitals-guard', 'vitals-host', 'spin')), '--seconds', seconds]
a, b = src.index('scenes = [threading.Thread('), src.index('def guarded(')
src = src[:a] + 'scenes=[threading.Thread(target=g) for g in (' + names + ',)]\n\n' + src[b:]
exec(compile(src, 'enforce.py', 'exec'))
