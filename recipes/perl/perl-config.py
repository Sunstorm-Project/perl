"""Read generated Perl config.sh as data; preserve target facts while rebinding build tools."""
from pathlib import Path
import re,shlex
ABI={'osname':'solaris','osvers':'2.7','archname':'sun4-solaris','ptrsize':'4','longsize':'4','ivsize':'4','nvsize':'8','byteorder':'4321','alignbytes':'8','shortsize':'2','intsize':'4','sizesize':'4','doublesize':'8','longlongsize':'8','longdblsize':'16','lseeksize':'8','ivtype':'long','uvtype':'unsigned long','nvtype':'double'}
def read_config(path):
    result={};pending=''
    for line in Path(path).read_text().splitlines(True):
        if not pending and (not line.strip() or line.lstrip().startswith(('#',':'))):continue
        pending+=line
        try:tokens=shlex.split(pending,comments=True,posix=True)
        except ValueError as error:
            if str(error) in ('No closing quotation','No escaped character'):continue
            raise
        if len(tokens)!=1:raise ValueError('captured config must contain only assignments')
        # Upstream configpm only reads canonical single-quoted assignments.
        canonical=re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*=(?:'[^']*'|\\')+\s*(?:#[^\n]*)?",pending.strip(),re.S)
        bookkeeping=re.fullmatch(r"(?:config_argc|PERL_(?:API_)?(?:REVISION|VERSION|SUBVERSION))=[0-9]+|PERL_CONFIG_SH=true",pending.strip())
        if not canonical and not bookkeeping:
            raise ValueError('non-canonical captured config assignment')
        match=re.fullmatch(r'([A-Za-z_][A-Za-z_0-9]*)=(.*)',tokens[0],re.S)
        if not match:raise ValueError('non-assignment in captured config')
        result[match[1]]=match[2];pending=''
    if pending:raise ValueError('unterminated captured config assignment')
    return result

def quote_config(value):
    return "'" + value.replace("'", "'\\''") + "'"

def write_rebound_config(original,path,values):
    """Preserve unchanged captured assignments byte for byte."""
    old=read_config(original)
    chunks=[];pending=''
    for line in Path(original).read_text().splitlines(True):
        if not pending and (not line.strip() or line.lstrip().startswith(('#',':'))):
            chunks.append(line);continue
        pending+=line
        try:tokens=shlex.split(pending,comments=True,posix=True)
        except ValueError:continue
        name=tokens[0].split('=',1)[0]
        chunks.append(pending if old[name]==values[name] else name+'='+quote_config(values[name])+'\n')
        pending=''
    if pending:raise ValueError('unterminated assignment')
    for name,value in values.items():
        if name not in old:chunks.append(name+'='+quote_config(value)+'\n')
    Path(path).write_text(''.join(chunks))
    if read_config(path)!=values:raise ValueError('rebound config roundtrip mismatch')

def validate(values,version='5.42.3'):
    for key,expected in dict(ABI,version=version).items():
        if values.get(key)!=expected:raise ValueError('target config mismatch: '+key)
    if not values.get('dynamic_ext'):raise ValueError('configured XS set must not be empty')
    configured=values['dynamic_ext'].split()
    if len(configured)!=len(set(configured)):raise ValueError('duplicate configured XS entries')
    expected=set(Path(__file__).with_name('expected-xs.txt').read_text().split())
    if set(values['dynamic_ext'].split())!=expected:raise ValueError('configured XS set differs from qualified Solaris7 policy')
    for key in ('use64bitall','use64bitint','useithreads','uselongdouble'):
        if values.get(key) not in ('undef',''):raise ValueError('unsupported target ABI policy: '+key)

BUILD_PATH_FIELDS=('ccflags','cppflags','ldflags','lddlflags','cccdlflags','ccdlflags','libpth','loclibpth','incpth','locincpth','usrinc','sysroot','glibpth','libsdirs','cpprun','cppstdin','libc','libsfound','libspath','timeincl','xlibpth')
# These values drive native ExtUtils builds; captured ABI/feature facts stay fixed.
NATIVE_TOOL_BINDINGS={
 'cc':'/opt/sst/bin/gcc','ld':'/opt/sst/bin/gcc','ar':'/opt/sst/bin/ar','sh':'/usr/xpg4/bin/sh',
 'full_ar':'/opt/sst/bin/ar','ranlib':'/opt/sst/bin/ranlib','nm':'/opt/sst/bin/nm',
 'cpp':'/opt/sst/bin/gcc -E','cpprun':'/opt/sst/bin/gcc -E',
 'cppstdin':'/opt/sst/bin/gcc -E','make':'make','hostperl':'',
 'hostgenerate':'','hostosname':'solaris','usecrosscompile':'undef',
 'targetarch':'','targethost':'','targetport':'','targetuser':'',
 'targetdir':'','targetenv':'','targetrun':'','targetto':'','targetfrom':'',
 'targetmkdir':'','run':'','to':'','from':'','sysroot':'','lns':'/usr/bin/ln -s',

}
def native_flags(value,sysroots,shadows):
    tokens=shlex.split(value);result=[];skip=False
    for token in tokens:
        if skip:skip=False;continue
        if token in ('--sysroot','-isysroot'):
            skip=True;continue
        if token=='-isystem':
            # Only the dedicated private override directory is removed.
            result.append(token);continue
        if result and result[-1]=='-isystem' and token in shadows:
            result.pop();continue
        if token.startswith('--sysroot=') or token.startswith('-Wl,-rpath-link,'):continue
        for root in sysroots:token=token.replace(root,'')
        result.append(token)
    return shlex.join(result)

def bind_native(values,sysroots,shadows):
    result=dict(values);changed=set()
    for key in BUILD_PATH_FIELDS:
        if key in result:
            result[key]=native_flags(result[key],sysroots,shadows);changed.add(key)
    for key,value in NATIVE_TOOL_BINDINGS.items():
        if key in result:result[key]=value;changed.add(key)
    validate(result)
    assert all(result[key]==value for key,value in values.items() if key not in changed)
    assert result['dynamic_ext']==values['dynamic_ext']
    return result

def target_flags(value,sysroot):
    result=[];path_next=False
    for token in shlex.split(value):
        if path_next and token.startswith('/'):token=sysroot+token
        path_next=token in ('-isystem','-iquote','-include','-I','-L')
        if token.startswith(('-I/','-L/')):token=token[:2]+sysroot+token[2:]
        if token.startswith('--sysroot='):raise ValueError('captured hint must not embed a cross sysroot')
        result.append(token)
    return shlex.join(result)

def cross_bind(values,args):
    import shutil
    result=dict(values)
    for name in ("sh","sed","awk","tr","ls","cp","ln","rm","mkdir","mv","cat","touch","chmod","sort","uniq","grep","expr"):
        if name in result:
            tool=shutil.which(name)
            if not tool:raise ValueError("missing host generator tool: "+name)
            result[name]=tool
    if "full_sed" in result:result["full_sed"]=shutil.which("sed")
    if "lns" in result:
        host_ln=shutil.which("ln")
        if not host_ln:raise ValueError("missing host generator tool: ln")
        result["lns"]=shlex.join((host_ln,"-s"))
    result.update(usecrosscompile='define',hostperl=str(Path(args.host)/'miniperl'),
        hostgenerate=str(Path(args.host)/'generate_uudmap'),hostosname='linux',
        cc=args.cc,ld=args.cc,ar=args.ar,full_ar=args.ar,ranlib=args.ranlib,nm=args.nm,
        make='make',targetarch='sparc-sun-solaris2.7')
    for key in ('targethost','targetport','targetuser','targetdir','targetenv','targetrun','targetto','targetfrom','targetmkdir','run','to','from'):
        result[key]=''
    # Native feature facts and compiler defines are one contract. Rebind
    # search paths only; shared flavor flags must not change these probes.
    root_flag='--sysroot='+args.sysroot
    result['ccflags']=target_flags(values['ccflags'],args.sysroot)+' '+root_flag
    result['cppflags']=target_flags(values.get('cppflags',''),args.sysroot)+' '+root_flag
    result['cpprun']=args.cc+' -E '+result['ccflags']+' '+result['cppflags']
    result['cppstdin']=result['cpprun']
    result['cpp']=result['cpprun']
    search=' '+root_flag+' -L'+args.sysroot+'/opt/sst/lib -L'+args.sysroot+'/usr/lib'
    result['ldflags']=target_flags(values.get('ldflags',''),args.sysroot)+search
    result['lddlflags']=target_flags(values['lddlflags'],args.sysroot)+search
    for key in ('libc','libpth','glibpth','libspath','libsdirs','libsfound','xlibpth','incpth','locincpth','usrinc','timeincl'):
        if key in values:
            result[key]=' '.join(args.sysroot+token if token.startswith('/') else token for token in shlex.split(values[key]))
    result['sysroot']=args.sysroot
    validate(result)
    return result

def install_native(args):
    import shutil,subprocess,tempfile
    values=read_config(args.config)
    flags=' '.join(values.get(k,'') for k in BUILD_PATH_FIELDS)
    roots=[]
    for token in shlex.split(flags):
        if token.startswith('--sysroot='):roots.append(token.split('=',1)[1])
    native=bind_native(values,sorted(set(roots),key=len,reverse=True),[])
    with tempfile.TemporaryDirectory(prefix='perl-native-config-') as folder:
        work=Path(folder);(work/'lib').mkdir();(work/'Porting').mkdir()
        for name in ('configpm','myconfig.SH'):shutil.copy2(Path(args.source)/name,work/name)
        shutil.copy2(Path(args.source)/'Porting/Glossary',work/'Porting/Glossary')
        git=Path(args.source)/'lib/Config_git.pl'
        if git.exists():shutil.copy2(git,work/'lib/Config_git.pl')
        write_rebound_config(args.config,work/'config.sh',native)
        subprocess.run([str(Path(args.host)/'miniperl'),'-Ilib','-I'+str(Path(args.host)/'lib'),'configpm'],cwd=work,check=True)
        compiler=Path(shlex.split(values['cc'])[0])
        private_roots=roots+[args.source,args.host]
        if compiler.is_absolute():private_roots.append(str(compiler.parent.parent))
        subprocess.run([str(Path(args.host)/'miniperl'),'-Ilib','-I'+str(Path(args.host)/'lib'),str(Path(__file__).with_name('check-native-config.pl')),*private_roots],cwd=work,check=True)
        destination=Path(args.destination)/args.prefix.lstrip('/')/'lib/perl5'/native['version']/native['archname']
        for name in ('Config.pm','Config_heavy.pl'):shutil.copy2(work/'lib'/name,destination/name)

def stage_check(args):
    values=read_config(args.config);validate(values)
    arch=Path(args.stage)/args.prefix.lstrip('/')/'lib/perl5'/values['version']/values['archname']
    for name in ('perl.h','XSUB.h','EXTERN.h','config.h','embed.h','libperl.a'):
        if not (arch/'CORE'/name).is_file() or not (arch/'CORE'/name).stat().st_size:raise ValueError('missing target CORE '+name)
    excluded={'XS/APItest','XS/Typemap','Devel/PPPort'} # upstream installperl test-only exclusions
    for name in values['dynamic_ext'].split():
        if name in excluded:continue
        path=arch/'auto'/name/(name.rsplit('/',1)[-1]+'.so')
        if not path.is_file() or not path.stat().st_size:raise ValueError('missing installed XS '+name)
    for path in Path(args.stage).rglob('buildcustomize.pl'):raise ValueError('build bootstrap module staged: '+str(path))
    for path in Path(args.stage).rglob('*'):
        if path.is_symlink() or not path.is_file():continue
        with path.open('rb') as stream:first=stream.readline(4096)
        if first.startswith(b'#!') and any(x in first for x in (b'/opt/cross',b'/opt/work',b'/repair',b'/tmp/sst',b'miniperl')):
            raise ValueError('host/build shebang staged: '+str(path))
    for key in BUILD_PATH_FIELDS:
        if any(x in values.get(key,'') for x in ('/usr/tgcware',)):raise ValueError('legacy target config '+key)

def host_library_identity(root):
    import hashlib,os
    root=Path(root)
    if not root.is_dir():raise ValueError('missing consumed host library tree')
    result={}
    for path in sorted(root.rglob('*')):
        name=path.relative_to(root).as_posix()
        if path.is_symlink():
            if path.is_dir():raise ValueError('host library directory symlink requires explicit materialization')
            result[name]={'link':os.readlink(path),'sha256':hashlib.sha256(path.read_bytes()).hexdigest()}
        elif path.is_file():result[name]={'sha256':hashlib.sha256(path.read_bytes()).hexdigest()}
    return result

def host_identity(args):
    import hashlib,platform,subprocess
    root=Path(args.host);config=read_config(root/'config.sh')
    if config.get('version')!=args.version or config.get('osname')!='linux':raise ValueError('wrong host helper source/version/OS')
    compiler_version=subprocess.check_output(['/usr/bin/gcc','-dumpfullversion','-dumpversion'],text=True).strip()
    if config.get('gccversion')!=compiler_version:raise ValueError('host helper compiler provenance mismatch')
    version=subprocess.check_output([str(root/'miniperl'),'-I'+str(root/'lib'),'-e','print $^V'],text=True)
    if version!='v'+args.version:raise ValueError('wrong host helper runtime version')
    return {'format':1,'version':args.version,'source_sha256':args.source_sha256,'host_machine':platform.machine(),
        'host_compiler_version':compiler_version,
        'host_compiler_target':subprocess.check_output(['/usr/bin/gcc','-dumpmachine'],text=True).strip(),
        'files':{name:hashlib.sha256((root/name).read_bytes()).hexdigest() for name in ('miniperl','generate_uudmap','config.sh')},'host_library':host_library_identity(root/'lib')}

def main():
    import argparse,hashlib,json,subprocess
    parser=argparse.ArgumentParser();commands=parser.add_subparsers(dest='command',required=True)
    for command in ('record-host','check-host'):
        p=commands.add_parser(command)
        for name in ('host','version','source-sha256'):p.add_argument('--'+name,required=True)
    p=commands.add_parser('validate-facts');p.add_argument('--config',required=True);p.add_argument('--version',required=True)
    p=commands.add_parser('validate')
    for name in ('config','provenance','version','source-sha256','compiler'):p.add_argument('--'+name,required=True)
    p=commands.add_parser('bind-cross')
    for name in ('config','output','host','cc','ar','ranlib','nm','sysroot'):p.add_argument('--'+name,required=True)
    p=commands.add_parser('install-native-config')
    for name in ('config','source','host','destination','prefix'):p.add_argument('--'+name,required=True)
    p=commands.add_parser('validate-stage')
    for name in ('config','stage','prefix'):p.add_argument('--'+name,required=True)
    args=parser.parse_args()
    if args.command in ('record-host','check-host'):
        identity=host_identity(args);stamp=Path(args.host)/'.sst-perl-host-helpers.json'
        if args.command=='record-host':stamp.write_text(json.dumps(identity,indent=2)+'\n')
        elif json.loads(stamp.read_text())!=identity:raise ValueError('host helper cache identity mismatch')
    elif args.command=='validate-facts':validate(read_config(args.config),args.version)
    elif args.command=='validate':
        values=read_config(args.config);validate(values,args.version)
        if values.get('usecrosscompile') not in ('undef',''):raise ValueError('hint must be native target configuration')
        meta=json.loads(Path(args.provenance).read_text())
        expected={'format':1,'perl_version':args.version,'source_sha256':args.source_sha256,'config_sha256':hashlib.sha256(Path(args.config).read_bytes()).hexdigest()}
        for key,value in expected.items():
            if meta.get(key)!=value:raise ValueError('configuration provenance mismatch: '+key)
        compiler=shlex.split(args.compiler)
        for key,flag in (('compiler_version','-dumpfullversion'),('compiler_target','-dumpmachine')):
            actual=subprocess.check_output(compiler+[flag],text=True).strip()
            if meta.get(key)!=actual:raise ValueError('configuration compiler mismatch: '+key)
            if key=='compiler_target' and actual!='sparc-sun-solaris2.7':raise ValueError('host compiler cannot build target Perl')
        if values.get('gccversion')!=meta.get('compiler_version'):raise ValueError('captured compiler version does not match provenance')
        if meta.get('target_c_standard')!='gnu17':raise ValueError('unqualified target C policy')
        standards=[token for token in shlex.split(values.get('ccflags','')) if token.startswith('-std=')]
        if not standards or standards[-1]!='-std=gnu17':raise ValueError('captured target C flags do not match qualified gnu17 policy')
    elif args.command=='bind-cross':
        values=read_config(args.config);validate(values);write_rebound_config(args.config,args.output,cross_bind(values,args))
    elif args.command=='install-native-config':install_native(args)
    elif args.command=='validate-stage':stage_check(args)
if __name__=='__main__':main()
