#!/bin/bash
set -eu
python3 - <<'PY'
import subprocess, pathlib, re, sys
old='meu'+'notch'
internal=['docs/'+x+'.md' for x in ['AUDITORIA','COMPARACAO','INVENTARIO','PLANO','UNIFICACAO','TESTES']]+['docs/loop/','scripts/loop/','.specs/','.claude/']
paths=subprocess.check_output(['git','ls-files','-z','--cached','--others','--exclude-standard']).decode().split('\0')
# Each exception binds one literal family to explicitly named consumers.
allow={}
def add(files, patterns):
 for f in files.split():allow.setdefault(f,[]).extend(patterns)
base='Sources/Beiral/'
add(base+'Clipboard/ClipSealer.swift',[old+'-historico'])
add(base+'Tray/Shelf.swift',[r'com\.'+old+r'\.tray\.origin'])
add(base+'Clipboard/ClipBackup.swift Tests/BeiralTests/Phase53Tests.swift',[old+'-backup'])
add(base+'System/SystemWindows.swift',['O '+'Meu'+'Notch agora é Beiral'])
add('Resources/Info.plist',['com.lucasruon.'+old+'.project','<string>'+old+'</string>'])
add(' '.join(base+x for x in ['App/AppDelegate.swift','System/URLCommand.swift','Capture/Editor/ProjectFile.swift','Capture/CaptureCoordinator.swift']),['"'+old+'"',r'\.'+old,old+'://'])
add('Tests/BeiralTests/Phase59Tests.swift Tests/BeiralTests/Phase64Tests.swift Tests/BeiralTests/Phase62Tests.swift Tests/BeiralTests/Phase65Tests.swift',[r'\.'+old,old+'://',old+':settings'])
hooks=['http://'+old+'/hook','x-'+old+'-[a-z]+',r'\.'+old+r'-backup',old+r'\.json','"'+old+'"']
add(' '.join(base+x for x in ['Agents/HookInstaller.swift','Agents/TerminalSender.swift','Settings/SettingsWindow.swift']),hooks)
add('Tests/BeiralTests/HookInstallerTests.swift Tests/BeiralTests/Phase20AgentTests.swift Tests/BeiralTests/Phase22Tests.swift Tests/BeiralTests/Phase56Tests.swift Tests/BeiralTests/Phase60Tests.swift',hooks)
add('Tests/BeiralTests/MigrationCompatibilityTests.swift',hooks+['Host: '+old,r'com\.'+old+r'\.tray\.origin'])
for kind in ['claude','codex','copilot','cursor','antigravity','grok']:add('Tests/BeiralTests/Fixtures/hook066-'+kind+'.json',hooks)
add('Tests/BeiralTests/Phase16Tests.swift Tests/BeiralTests/Phase26Tests.swift Tests/BeiralTests/Phase66Tests.swift',hooks)
add('Tests/BeiralTests/Phase63Tests.swift',[old+'://',r'\.'+old])
failed=False
for name in sorted(set(paths)):
 p=pathlib.Path(name)
 if not p.is_file():continue
 if any(name==x or (x.endswith('/') and name.startswith(x)) for x in internal):
  print(f'{name}:1: internal path');failed=True;continue
 data=p.read_bytes()
 if b'\0' in data:continue
 try:lines=data.decode('utf-8').splitlines()
 except UnicodeError:continue
 for n,line in enumerate(lines,1):
  bad=any(t.lower() in line.lower() for t in ['Notch'+'Nook','Ghi'+'dra','/Users/'+'lu'+'cas'+'ruon'])
  personal=re.sub('Lu'+'cas'+'Ruon|lu'+'cas'+'ruon','',line)
  if name!='LICENSE' and re.search('Lu'+'cas',personal,re.I):bad=True
  mail_text=re.sub(r'[\w-]+@[2-3]x\.(?:png|jpg|jpeg|gif|tiff|pdf)\b','',line,flags=re.I)
  if re.search(r'[a-zA-Z0-9.!#$%&\x27*+/=?^_`{|}~-]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+',mail_text):bad=True
  rest=line
  if name not in [base+'System/Rename.swift','Tests/BeiralTests/Phase65Tests.swift']:
   for pattern in allow.get(name,[]):rest=re.sub('(?:'+pattern+')'+('' if pattern.endswith('://') else '(?![a-zA-Z0-9_])'),'',rest,flags=re.I)
   if old in rest.lower():bad=True
  if bad:print(f'{name}:{n}: forbidden content');failed=True
sys.exit(1 if failed else 0)
PY
