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
    if ($line -eq 'devices -l') { return $script:line }
    if ($line -eq '-t 5 get-serialno') {return $script:phone}
    throw 'Unexpected request'
}
function Phone([string]$line) {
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
function StagePc([string]$name,[byte[]]$bytes) {
    Live
    $dest=Join-Path $private "$name.json"
    $file=[Owned]::NewFile($dest+'.stage',[IO.MemoryStream]::new($bytes),$bytes.Length)
    $held.Add($file.Publish($dest))
}
function Exact($obj,[string]$keys) {
    Require ((($obj.PSObject.Properties.Name | Sort-Object) -join ',') -ceq $keys)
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


$facts=Topology
Require ($facts.ai -eq 7 -and $facts.wi -eq 8)
$script:line="phone1 device transport_id:5`nphone2 device transport_id:6"
Denied {Topology}
$script:line='phone1 device transport_id:5'
$script:phone='changed'
Denied {Topology}
$script:phone='phone1'
$script:peerIndex=9
Denied {Topology}
$script:peerIndex=7
$script:gateway='192.168.3.3'
Denied {Topology}
$script:gateway='0.0.0.0'
$script:routes=2
Denied {Topology}
$script:routes=1
$script:owner='other'
Denied {Topology}
$script:owner='phone1'
$script:stopped=$true
Denied {Topology}
$script:stopped=$false
$null=Topology

$held=[Collections.Generic.List[Owned]]::new()
$root=Join-Path $env:RUNNER_TEMP ('fixture-'+[guid]::NewGuid().ToString('N'))
$held.Add([Owned]::DirectoryNew($root))
$private=Join-Path $root 'usb-probe'
$held.Add([Owned]::DirectoryNew($private))
$out=[IO.MemoryStream]::new()
$write=[IO.Compression.ZipArchive]::new($out,[IO.Compression.ZipArchiveMode]::Create,$true)
foreach ($entry in @('dummy.bin','data/a.bin','data/subfolder/b.bin')) {
    $file=$write.CreateEntry($entry).Open()
    $file.WriteByte(42)
    $file.Dispose()
}
$write.Dispose()
$zip=$out.ToArray()
ExpandOwned
Require ($held.Count -eq 7)
StagePc request (EncodeMap @{run=$Run;local=$facts.pc;remote=$facts.android;index=$facts.wi})
$obj=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $private 'request.json')))
Exact $obj 'index,local,remote,run'
Require ($obj.run -ceq $Run)
for ($i=$held.Count-1;$i -ge 0;$i--) {$held[$i].Delete()}
Require (!(Test-Path -LiteralPath $root))
Write-Output 'Synthetic route, staging and deletion controls passed'
