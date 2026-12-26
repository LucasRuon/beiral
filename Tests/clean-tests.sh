#!/bin/bash
set -u
python3 - <<'PY'
import pathlib, subprocess, tempfile, sys
root=pathlib.Path.cwd(); checker=root/'Tests/clean-check.sh'; failed=False
old='Meu'+'Notch'; lower=old.lower()
def run(args,cwd=root):return subprocess.run(args,cwd=cwd,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
def proof(name,action):
 global failed
 try:
  assert action(),name
  print('ok - '+name)
 except Exception as error:
  print('not ok - '+name+': '+str(error),file=sys.stderr);failed=True
def history():
 roots=run(['git','rev-list','--max-parents=0','HEAD'])
 if roots.returncode or len(roots.stdout.splitlines())!=1:return False
 for commit in ['712f2a02206ffdddebb2978591fb0a3aea3e33fc','fa7952580f3d3bda2bb227d07a3932ceba9dd308','edf75e7']:
  if run(['git','merge-base','--is-ancestor',commit,'HEAD']).returncode==0:return False
 return True
def internal():
 paths=run(['git','ls-files']).stdout.splitlines()
 forbidden=['docs/'+x+'.md' for x in ['AUDITORIA','COMPARACAO','INVENTARIO','PLANO','UNIFICACAO','TESTES']]+['docs/loop/','scripts/loop/','.specs/','.claude/']
 if any(any(p==x or (x.endswith('/') and p.startswith(x)) for x in forbidden) for p in paths):return False
 return all(run(['git','check-ignore',x+'probe']).returncode==0 for x in ['.specs/','.claude/','.reanimate/'])
def case(path,text,accepted):
 with tempfile.TemporaryDirectory(prefix='beiral-clean-') as d:
  repo=pathlib.Path(d);assert run(['git','init','-q'],repo).returncode==0
  p=repo/path;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(text+'\n')
  assert run(['git','add','--',path],repo).returncode==0
  result=run(['bash',str(checker)],repo)
  return result.returncode==0 if accepted else result.returncode==1 and path+':1:' in result.stdout
def forbidden():
 terms=['Notch'+'Nook','Ghi'+'dra','/Users/'+'lu'+'casruon','Lu'+'cas','person'+chr(64)+'example.org','git'+chr(64)+'github.com']
 return all(case('sample.txt',term,False) for term in terms) and case('sample.txt','icon@2x.png',True) and run(['bash',str(checker)]).returncode==0
def legacy():
 # Nine migration families, each paired with an unrelated location that must reject it.
 rows=[('Sources/Beiral/System/Rename.swift',old),
 ('Sources/Beiral/Clipboard/ClipSealer.swift',lower+'-historico'),
 ('Sources/Beiral/Tray/Shelf.swift','com.'+lower+'.tray.origin'),
 ('Sources/Beiral/Clipboard/ClipBackup.swift',lower+'-backup'),
 ('Sources/Beiral/System/URLCommand.swift','"'+lower+'"'),
 ('Sources/Beiral/Capture/Editor/ProjectFile.swift','.'+lower),
 ('Sources/Beiral/Agents/HookInstaller.swift','http://'+lower+'/hook'),
 ('Sources/Beiral/Agents/TerminalSender.swift','x-'+lower+'-tty'),
 ('Sources/Beiral/Agents/HookInstaller.swift','"'+lower+'" '+lower+'.json .'+lower+'-backup')]
 return all(case(path,text,True) and case('unrelated.swift',text,False) and case(path,old+'Unexpected',False) for path,text in rows[1:]) and case(*rows[0],True) and case('unrelated.swift',old,False)
proof('single root commit without '+old+' history',history)
proof('internal paths are absent and ignored',internal)
proof('forbidden terms are rejected and the tree is clean',forbidden)
proof('old name allowed only where the migration needs it',legacy)
sys.exit(1 if failed else 0)
PY
