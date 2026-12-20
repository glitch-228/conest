$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
function Require([bool]$ok) { if (!$ok) { throw ('Fixture assertion at line '+$MyInvocation.ScriptLineNumber) } }
function Denied([scriptblock]$test) {
    $rejected=$false
    try { & $test } catch { $rejected=$true }
    if (!$rejected) {throw ('Unexpected success at fixture line '+$MyInvocation.ScriptLineNumber)}
}
$Run='a'*32
$script:serial=''
$script:transport=''
$script:phone='phone1'
$script:owner='phone1'
$script:stopped=$false
$script:gateway='0.0.0.0'
$script:routes=1
$script:peerIndex=7
$script:line='phone1 device transport_id:5'
function Live { Require (!$script:stopped) }
function Adb([string]$line) {
    if ($line -like '* install *') {Require (!$script:installed);$script:installed=$true;return 'Success'}
    if ($line -like '* uninstall *') {Require $script:installed;$script:installed=$false;return 'Success'}
    if ($line -eq 'devices -l') { return $script:line }
    if ($line -eq '-t 5 get-serialno') {return $script:phone}
    throw 'Unexpected request'
}
function Phone([string]$line) {
    if ($line -eq 'dumpsys power') {return 'mWakefulness=Awake'}
    if ($line -eq 'dumpsys window policy') {return 'showing=false'}
    if ($line -like 'run-as fixture*') {return ''}
    if ($line -like 'am start *') {return 'Status: ok'}
    switch ($line) {
        'am get-current-user' {return '0'}
        'pm list users' {return 'UserInfo{0:fixture}'}
        'ip -o -4 addr show' {return ($script:peerIndex.ToString()+': rndis0 inet 192.168.3.1/24 scope global')}
        'ip -4 route get 192.168.3.2' {return '192.168.3.2 dev rndis0 src 192.168.3.1'}
        default {throw 'Unexpected request'}
    }
}
function Find-NetRoute($RemoteIPAddress) {
    Require ($RemoteIPAddress -ceq '192.168.3.1')
    [pscustomobject]@{CimClass=@{CimClassName='MSFT_NetRoute'};InterfaceIndex=8;NextHop=$script:gateway;DestinationPrefix='192.168.3.0/24'}
    [pscustomobject]@{CimClass=@{CimClassName='MSFT_NetIPAddress'};InterfaceIndex=8;IPAddress='192.168.3.2';PrefixLength=24}
}
function Get-NetRoute($AddressFamily,$DestinationPrefix) {
    for ($i=0;$i -lt $script:routes;$i++) { [pscustomobject]@{InterfaceIndex=8} }
}
function Get-CimInstance($ClassName,$Filter) { [pscustomobject]@{PNPDeviceID='USB\adapter'} }
function Get-PnpDevice([switch]$PresentOnly) {[pscustomobject]@{InstanceId='USB\fixture';FriendlyName='ADB'}}
function Get-PnpDeviceProperty($InstanceId,$KeyName,$ErrorAction) {
    $id=if ($InstanceId -eq 'USB\adapter') {$script:owner} else {'phone1'}
    [pscustomobject]@{Data=('USB\VID_0001&PID_0002\'+$id)}
}
Add-Type -AssemblyName System.IO.Compression
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Text;
using System.Security.Principal;
using System.Security.AccessControl;
public sealed class Owned {
    [StructLayout(LayoutKind.Sequential)]
    struct Identity {
        public uint attrs, createdLow, createdHigh, accessLow, accessHigh, writeLow, writeHigh,
            volume, sizeHi, sizeLo, links, indexHi, indexLo;
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern bool CreateDirectoryW(string p,ref Security security);
    [StructLayout(LayoutKind.Sequential)]
    struct Security {
        public int size;
        public IntPtr descriptor;
        public int inherit;
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern SafeFileHandle CreateFileW(string p,uint access,uint share,IntPtr security,uint action,uint flags,IntPtr template);
    [DllImport("kernel32.dll")] static extern bool GetFileInformationByHandle(SafeFileHandle h,out Identity info);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle h,StringBuilder name,uint size,uint flags);
    [DllImport("kernel32.dll")]
    static extern bool SetFileInformationByHandle(SafeFileHandle h,uint kind,ref byte value,uint size);
    [DllImport("kernel32.dll",EntryPoint="SetFileInformationByHandle",SetLastError=true)]
    static extern bool Rename(SafeFileHandle h,uint kind,IntPtr data,uint size);
    readonly string path;
    readonly bool folder;
    SafeFileHandle lease;
    Identity proof;
    static void Check(bool ok,[System.Runtime.CompilerServices.CallerLineNumber] int line=0){if(!ok) throw new IOException("Ownership check failed at "+line);}
    static Identity Inspect(SafeFileHandle h,string p,bool dir){
        var info=new Identity();
        Check(!h.IsInvalid && GetFileInformationByHandle(h,out info));
        Check((info.attrs&1024)==0 && ((info.attrs&16)!=0)==dir && (dir || info.links==1));
        var name=new StringBuilder(1024);
        uint n=GetFinalPathNameByHandleW(h,name,1024,0);
        Check(n>0 && n<1024 && string.Equals(name.ToString(),@"\\?\"+p,StringComparison.OrdinalIgnoreCase));
        return info;
    }
    static bool Same(Identity a,Identity b){
        return a.volume==b.volume && a.indexHi==b.indexHi && a.indexLo==b.indexLo &&
            a.createdHigh==b.createdHigh && a.createdLow==b.createdLow;
    }
    Owned(string name,bool dir){
        path=name;folder=dir;
        lease=CreateFileW(path,0x80000000,dir?3u:1u,IntPtr.Zero,3,0x02200000,IntPtr.Zero);
        proof=Inspect(lease,path,dir);
        var owner=dir ? Directory.GetAccessControl(path).GetOwner(typeof(SecurityIdentifier))
                      : File.GetAccessControl(path).GetOwner(typeof(SecurityIdentifier));
        using(var token=WindowsIdentity.GetCurrent()){
            Check(owner.Equals(token.User) || (!dir && owner.Equals(token.Owner)));
        }
    }
    public static Owned DirectoryNew(string name){
        // Set a private inherited ACL and explicit user owner at exclusive creation.
        var security=new DirectorySecurity();
        var user=WindowsIdentity.GetCurrent().User;
        security.SetOwner(user);
        security.SetAccessRuleProtection(true,false);
        security.AddAccessRule(new FileSystemAccessRule(user,FileSystemRights.FullControl,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
            PropagationFlags.None,AccessControlType.Allow));
        var binary=security.GetSecurityDescriptorBinaryForm();
        var pinned=GCHandle.Alloc(binary,GCHandleType.Pinned);
        try {
            var sa=new Security {size=Marshal.SizeOf(typeof(Security)),descriptor=pinned.AddrOfPinnedObject()};
            Check(CreateDirectoryW(name,ref sa));
        } finally { pinned.Free(); }
        return new Owned(name,true);
    }
    public static Owned NewFile(string name,Stream data,long expected){
        Identity id;
        using(var output=new FileStream(name,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
            id=Inspect(output.SafeFileHandle,name,false);
            data.CopyTo(output);
            Check(output.Length==expected);
            output.Flush();
        }
        var owned=new Owned(name,false);
        Check(Same(id,owned.proof));
        return owned;
    }
    public static Owned Control(string name,DateTime earliest){
        var owned=new Owned(name,false);
        var size=owned.proof;
        Check(size.sizeHi==0 && size.sizeLo<=1024 && File.GetCreationTimeUtc(name)>=earliest);
        return owned;
    }
    public Owned Publish(string destination){
        Check(!folder && Path.GetDirectoryName(destination)==Path.GetDirectoryName(path));
        Check(Same(Inspect(lease,path,false),proof));
        lease.Close();
        using(var handle=CreateFileW(path,0x10080,7,IntPtr.Zero,3,0x02200000,IntPtr.Zero)){
            Check(Same(Inspect(handle,path,false),proof));
            // FILE_RENAME_INFO with ReplaceIfExists=false and no RootDirectory.
            var bytes=Encoding.Unicode.GetBytes(destination);
            var lengthOffset=IntPtr.Size*2;
            var data=new byte[lengthOffset+4+bytes.Length+2];
            Buffer.BlockCopy(BitConverter.GetBytes(bytes.Length),0,data,lengthOffset,4);
            Buffer.BlockCopy(bytes,0,data,lengthOffset+4,bytes.Length);
            var pinned=GCHandle.Alloc(data,GCHandleType.Pinned);
            try {
                Check(Rename(handle,3,pinned.AddrOfPinnedObject(),(uint)data.Length));
                Check(Same(Inspect(handle,destination,false),proof));
            } finally {pinned.Free();}
        }
        var published=new Owned(destination,false);
        Check(Same(published.proof,proof));
        return published;
    }
    public void Delete(){
        var old=Inspect(lease,path,folder);
        Check(Same(old,proof));
        lease.Close();
        using(var handle=CreateFileW(path,0x10080,7,IntPtr.Zero,3,0x02200000,IntPtr.Zero)){
            Check(Same(Inspect(handle,path,folder),old));
            byte value=1;
            Check(SetFileInformationByHandle(handle,4,ref value,1));
        }
        Check(!File.Exists(path) && !Directory.Exists(path));
    }
}
'@
function PinPhone {
    $lines=@((Adb 'devices -l') -split '\r?\n' | Where-Object { $_.Trim() -and !($_.StartsWith('List of devices attached')) })
    Require ($lines.Count -eq 1)
    Require ($lines[0] -cmatch '^([a-zA-Z0-9_.-]+)\s+device\s+.*transport_id:(\d+)\s*$')
    $device=$Matches[1];$id=$Matches[2]
    Require ($device -notmatch '^(emulator-|adb-|-)')
    if (!$script:serial) { $script:serial=$device;$script:transport=$id }
    Require ($script:serial -ceq $device -and $script:transport -ceq $id)
    Require ((Adb "-t $id get-serialno") -ceq $device)
    Require ((Phone 'am get-current-user') -ceq '0')
    $users=@((Phone 'pm list users') -split '\r?\n' | Where-Object { $_ -match 'UserInfo' })
    Require ($users.Count -eq 1 -and $users[0] -match 'UserInfo\{0:')
}
function Ancestry([string]$id) {
    for ($i=0;$i -lt 6;$i++) {
        if ($id -match '^USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}\\([^\\]+)$') {
            if ($Matches[1] -ieq $script:serial) {return $id}
            return ''
        }
        $id=(Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_Parent -ErrorAction Stop).Data
        if (!$id -or !$id.StartsWith('USB\')) {break}
    }
    return ''
}
$script:networkProof=''
function Topology {
    Live
    PinPhone
    $phones=@()
    foreach ($line in ((Phone 'ip -o -4 addr show') -split '\r?\n')) {
        if ($line -match '^(\d+):\s+((?:rndis|usb|ncm)\d+)\s+inet\s+([0-9.]+)/(\d+)\s') {
            $phones+=@{index=[int]$Matches[1];nic=$Matches[2];ip=$Matches[3];prefix=[int]$Matches[4]}
        }
    }
    Require ($phones.Count -eq 1)
    $phone=$phones[0]
    Require ($phone.ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' -and $phone.prefix -ge 16 -and $phone.prefix -le 30)
    $path=@(Find-NetRoute -RemoteIPAddress $phone.ip)
    $route=@($path | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_NetRoute' })
    $source=@($path | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_NetIPAddress' })
    Require ($source.Count -eq 1 -and $route.Count -eq 1)
    $iface=[int]$source[0].InterfaceIndex
    $pc=$source[0].IPAddress
    Require ($iface -gt 0 -and $route[0].InterfaceIndex -eq $iface -and $route[0].NextHop -eq '0.0.0.0')
    Require ($source[0].PrefixLength -eq $phone.prefix -and $route[0].DestinationPrefix.EndsWith('/'+$phone.prefix))
    $routes=@(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix $route[0].DestinationPrefix)
    Require ($routes.Count -eq 1 -and $routes[0].InterfaceIndex -eq $iface)
    $nic=Get-CimInstance Win32_NetworkAdapter -Filter "InterfaceIndex = $iface"
    Require ($nic.PNPDeviceID.StartsWith('USB\'))
    $parent=Ancestry $nic.PNPDeviceID
    Require (![string]::IsNullOrEmpty($parent))
    $links=@(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId.StartsWith('USB\') -and $_.FriendlyName -match 'ADB' })
    Require ($links.Count -eq 1 -and (Ancestry $links[0].InstanceId) -eq $parent)
    $back=Phone "ip -4 route get $pc"
    Require ($back -notmatch '\bvia\b' -and $back -match ('\bdev '+$phone.nic+'\b') -and $back -match ('\bsrc '+[regex]::Escape($phone.ip)+'\b'))
    $proof=@($parent,$nic.PNPDeviceID,$iface,$pc,$phone.index,$phone.nic,$phone.ip,$phone.prefix) -join '|'
    if (!$script:networkProof){$script:networkProof=$proof}
    Require ($proof -ceq $script:networkProof)
    Live
    return @{pc=$pc;android=$phone.ip;wi=$iface;ai=$phone.index}
}

function EncodeMap($map) { [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $map -Compress -Depth 4)) }
$out=[IO.MemoryStream]::new()
$write=[IO.Compression.ZipArchive]::new($out,[IO.Compression.ZipArchiveMode]::Create,$true)
foreach ($entry in @('dummy.bin','data/a.bin','data/subfolder/b.bin')) {
    $file=$write.CreateEntry($entry).Open()
    $file.WriteByte(42)
    $file.Dispose()
}
$write.Dispose()
$zip=$out.ToArray()
$pkg='fixture'
$activity='test'
$apk=[byte[]](3,1,4,1,5,9)
$apkSize=$apk.Length
$apkHash=[BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($apk)).Replace('-','')
function PackageAbsent {Require (!$script:installed)}
function Preservation {return 'fixture'}
function InstalledDigest {Require $script:installed;return 'fresh'}
function ConfirmInstallation {Require ($script:installed -and $script:installedAt -eq 'fresh')}
function PutAndroid($name,$value) {
    Require $script:installed
    if ($name -eq 'peer') { $script:released=$true }
}
function ReadAndroid($kind) {
    if ($kind -eq 'ready') {
        if ($script:case -eq 'stopped') { $stop.IsCompleted=$true;throw 'Stopped' }
        return (ConvertTo-Json -Compress -InputObject @{side='android';run=$Run;port=7801;key=('a'*43+'=')})
    }
    Require $script:released
    if ($kind -eq 'armed') { return (ConvertTo-Json -Compress -InputObject @{side='android';run=$Run}) }
    Require ($kind -eq 'result')
    return (ConvertTo-Json -Compress -InputObject @{side='android';run=$Run;ok=$true;interfaceCurrent=$true;accepted=1;sent=1;verified=1;sentFrom=1010;receivedFrom=2020})
}
function NewOutput($name,[byte[]]$bytes) {
    $out=[IO.File]::Open((Join-Path $private ($name+'.json')),[IO.FileMode]::CreateNew)
    try { $out.Write($bytes,0,$bytes.Length) } finally { $out.Dispose() }
}
function Scenario {
    $Run=[guid]::NewGuid().ToString('N')
    $stop=@{IsCompleted=$false}
    $script:released=$false
    $script:installed=$false
function StagePc([string]$name,[byte[]]$bytes) {
    Live
    $dest=Join-Path $private "$name.json"
    $file=[Owned]::NewFile($dest+'.stage',[IO.MemoryStream]::new($bytes),$bytes.Length)
    $held.Add($file.Publish($dest))
}
function Exact($obj,[string]$keys) {
    Require ((($obj.PSObject.Properties.Name | Sort-Object) -join ',') -ceq $keys)
}
function ReadControl([string]$side,[string]$kind) {
    $pendingLease=$null
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $name=Join-Path $private "$kind.json"
    while ($timer.Elapsed.TotalSeconds -lt 30) {
        Live
        Require (!$process.HasExited)
        $raw=''
        if ($side -ceq 'android') {
            $raw=ReadAndroid $kind
        } elseif ([IO.File]::Exists($name)) {
            if ($null -eq $pendingLease) {
                try { $item=[Owned]::Control($name,$launchTime) } catch {
                    Start-Sleep -Milliseconds 250
                    continue
                }
                $pendingLease=$item
            }
            $raw=[IO.File]::ReadAllText($name)
        }
        Require ($raw.Length -le 1024)
        if ($raw.Length -gt 0) {
            $object=$null
            try { $object=ConvertFrom-Json -InputObject $raw } catch { }
            if ($null -ne $object) {
                Require ($object.run -ceq $Run -and $object.side -ceq $side)
                if ($kind -eq 'result' -and $object.ok -is [bool] -and !$object.ok) {
                    Exact $object 'ok,run,side'
                    if ($side -ceq 'windows') {
                        $captured[$kind]=$true
                        $held.Add($pendingLease)
                    }
                    throw 'Probe refused'
                }
                if ($kind -eq 'ready') {
                    Exact $object 'key,port,run,side'
                    Require ($object.key -is [string] -and $object.key -cmatch '^[A-Za-z0-9+/]{43}=$')
                    Require ($object.port -is [int] -or $object.port -is [long])
                    Require ($object.port -ge 1024 -and $object.port -le 65535)
                } elseif ($kind -eq 'armed') {
                    Exact $object 'run,side'
                } else {
                    Exact $object 'accepted,interfaceCurrent,ok,receivedFrom,run,sent,sentFrom,side,verified'
                }
                if ($side -ceq 'windows') {
                    $captured[$kind]=$true
                    $held.Add($pendingLease)
                }
                return $object
            }
        }
        Start-Sleep -Milliseconds 350
    }
    throw 'Missing control'
}
function ExpandOwned {
    $archive=[IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($zip),[IO.Compression.ZipArchiveMode]::Read)
    try {
        $dirs=@{$root=$true}
        foreach ($entry in $archive.Entries) {
            Live
            $rel=$entry.FullName.Replace('/','\').TrimEnd('\')
            $parts=$rel.Split('\')
            Require ($parts.Count -gt 0 -and $parts.Count -le 32)
            $parent=$root
            foreach ($part in $parts) {
                Require ($part.Length -gt 0 -and $part -notmatch '[:<>"/|?*]|[. ]$' -and $part -notin @('usb-probe','probe.apk'))
                $parent=Join-Path $parent $part
                if ($parent -eq (Join-Path $root $rel) -and $entry.Name) {break}
                if (!$dirs.ContainsKey($parent)) {
                    $held.Add([Owned]::DirectoryNew($parent))
                    $dirs[$parent]=$true
                }
            }
            if (!$entry.Name) {continue}
            $stream=$entry.Open()
            try { $held.Add([Owned]::NewFile($parent,$stream,$entry.Length)) }
            finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
}

$held=[Collections.Generic.List[Owned]]::new()
$captured=@{}
$script:installedAt=''
$installationPossible=$false
$process=$null
$knownRoot=$false
$rootAttempted=$false
$status='blocked'
$clean=$true
$previous=$null
try {
    $nic=Topology
    PackageAbsent
    $previous=Preservation
    $power=Phone 'dumpsys power'
    Require ($power -match '\bmWakefulness=Awake\b')
    $policy=Phone 'dumpsys window policy'
    Require ($policy -match '(?m)^\s*showing=false\s*$' -and $policy -notmatch '(?m)^\s*showing=true\s*$')
    $temp=$env:RUNNER_TEMP
    Require ($temp -match '^[A-Za-z]:\\' -and [IO.DriveInfo]::new([IO.Path]::GetPathRoot($temp)).DriveType -eq 'Fixed')
    for ($dir=[IO.DirectoryInfo]::new($temp);$null -ne $dir;$dir=$dir.Parent) {
        Require ($dir.Exists -and !($dir.Attributes -band [IO.FileAttributes]::ReparsePoint))
    }
    $root=Join-Path $temp ('ConestUsb-'+$Run)
    $private=Join-Path $root 'usb-probe'
    $apkPath=Join-Path $root 'probe.apk'
    Live
    $rootAttempted=$true
    $held.Add([Owned]::DirectoryNew($root))
    $knownRoot=$true
    $held.Add([Owned]::DirectoryNew($private))
    $held.Add([Owned]::NewFile($apkPath,[IO.MemoryStream]::new($apk),$apkSize))
    ExpandOwned
    Require ((Get-FileHash -LiteralPath $apkPath -Algorithm SHA256).Hash -ieq $apkHash)
    $null=Topology
    PackageAbsent
    Live
    $installationPossible=$true
    $install=Adb ('-t '+$script:transport+' install -R --user 0 "'+$apkPath+'"') 45
    Require ($install -match '(?m)^Success\s*$')
    PinPhone
    $script:installedAt=InstalledDigest
    $null=Phone "run-as $pkg mkdir -p files"
    $null=Phone "run-as $pkg mkdir files/usb-probe"
    $script:requestBytes=[byte[]](EncodeMap @{run=$Run;local=$nic.android;remote=$nic.pc;index=$nic.ai})
    PutAndroid request $script:requestBytes
    ConfirmInstallation
    StagePc request (EncodeMap @{run=$Run;local=$nic.pc;remote=$nic.android;index=$nic.wi})
    $null=Topology
    $status='failed'
    Live
    $start=Phone "am start -W --user 0 -n $pkg/$activity"
    Require ($start -match '(?m)^Status: ok\s*$')
    Live
    $launchTime=[DateTime]::UtcNow

    $process=@{HasExited=$false}
    NewOutput started ([byte[]]@())
    NewOutput ready (EncodeMap @{run=$Run;side='windows';port=7802;key=('b'*43+'=')})
    if ($script:case -eq 'failed') { NewOutput result (EncodeMap @{run=$Run;side='windows';ok=$false}) }
    if ($script:case -eq 'complete') { NewOutput result (EncodeMap @{run=$Run;side='windows';ok=$true;interfaceCurrent=$true;accepted=1;sent=1;verified=1;sentFrom=2020;receivedFrom=1010}) }
    $w=ReadControl windows ready
    $held.Add([Owned]::Control((Join-Path $private 'started.json'),$launchTime))
    $captured['started']=$true
    $a=ReadControl android ready
    Require ($a.key -cne $w.key)
    ConfirmInstallation
    $null=Topology
    PutAndroid peer (EncodeMap $w)
    $null=ReadControl android armed
    ConfirmInstallation
    $null=Topology
    Require (!$process.HasExited)
    StagePc peer (EncodeMap $a)
    $android=ReadControl android result
    $windows=ReadControl windows result
    ConfirmInstallation
    $null=Topology
    $status='complete'
} catch {
    if ($stop.IsCompleted) {$status='stopped'} elseif ($script:case -ne 'failed') {throw}
} finally {
    if ($null -ne $process) {
        $process.HasExited=$true
        # A stopped owner may have published controls since the last read.
        # Claim only expected complete controls tied to this exact private run.
        foreach ($kind in @('started','ready','result')) {
            if ($captured.ContainsKey($kind)) {continue}
            $name=Join-Path $private ($kind+'.json')
            if (![IO.File]::Exists($name)) {continue}
            try {
                $lease=[Owned]::Control($name,$launchTime)
                if ($kind -eq 'started') {
                    Require ([IO.FileInfo]::new($name).Length -eq 0)
                } else {
                    $obj=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($name))
                    Require ($obj.run -ceq $Run -and $obj.side -ceq 'windows')
                    if ($kind -eq 'ready') { Exact $obj 'key,port,run,side' }
                    elseif ($obj.ok -is [bool] -and !$obj.ok) { Exact $obj 'ok,run,side' }
                    else { Exact $obj 'accepted,interfaceCurrent,ok,receivedFrom,run,sent,sentFrom,side,verified' }
                }
                $held.Add($lease)
            } catch { $clean=$false }
        }
    }
    if ($installationPossible) {
        try {
            ConfirmInstallation
            $removed=Adb ('-t '+$script:transport+' uninstall '+$pkg) 20
            Require ($removed -match '(?m)^Success\s*$')
            PinPhone
            PackageAbsent
        } catch { $clean=$false }
    }
    if ($rootAttempted) {
        if (!$knownRoot) { $clean=$false }
        else {
            for ($i=$held.Count-1;$i -ge 0;$i--) {
                try { $held[$i].Delete() } catch { $clean=$false }
            }
            if ([IO.Directory]::Exists($root)) { $clean=$false }
        }
    }
    if ($rootAttempted) {
        try {
            PinPhone
            Require ($previous -and (Preservation) -ceq $previous)
        } catch { $clean=$false }
    }
}

Require ($status -eq $script:case)
Require ($clean -and !$script:installed -and !(Test-Path -LiteralPath $root))
if ($script:case -eq 'complete') {Require ($windows.sentFrom -eq $android.receivedFrom -and $windows.receivedFrom -eq $android.sentFrom)}
if ($script:case -eq 'stopped') {Require (!$script:released)}
}
foreach ($script:case in @('complete','failed','stopped')) {
    Scenario
    Write-Output ('Synthetic cleanup passed for '+$script:case)
}
