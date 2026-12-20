$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
function Require([bool]$ok) { if (!$ok) { throw ('Precondition failed at fixture line '+$MyInvocation.ScriptLineNumber) } }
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
function Denied([scriptblock]$test) {
    $rejected=$false
    try { & $test } catch { $rejected=$true }
    if (!$rejected) {throw ('Unexpected success at fixture line '+$MyInvocation.ScriptLineNumber)}
}
$path=Join-Path $env:RUNNER_TEMP ('synthetic-'+[guid]::NewGuid().ToString('N'))
$owner=[Owned]::DirectoryNew($path)
Denied { [Owned]::DirectoryNew($path) }
Denied { [IO.Directory]::Delete($path) }
$staged=Join-Path $path stage
$final=Join-Path $path ready
$data=[byte[]](42,54,1,2)
$expected=[BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($data)).Replace('-','')
$file=[Owned]::NewFile($staged,[IO.MemoryStream]::new($data),4)
Require ((Get-FileHash -LiteralPath $staged).Hash -ceq $expected)
Denied { [Owned]::NewFile($staged,[IO.MemoryStream]::new([byte[]](42)),1) }
Require ((Get-FileHash -LiteralPath $staged).Hash -ceq $expected)
$published=$file.Publish($final)
Require (!(Test-Path -LiteralPath $staged))
Require ((Get-FileHash -LiteralPath $final).Hash -ceq $expected)
Denied { [IO.File]::Delete($final) }
Require ((Get-FileHash -LiteralPath $final).Hash -ceq $expected)
$published.Delete()
Require (!(Test-Path -LiteralPath $final))
$start=[DateTime]::UtcNow.AddSeconds(-1)
$stream=[IO.File]::Open($final,[IO.FileMode]::CreateNew)
try { $stream.Write($data,0,$data.Length) } finally { $stream.Dispose() }
$captured=[Owned]::Control($final,$start)
$captured.Delete()
$owner.Delete()
Require (!(Test-Path -LiteralPath $path))
Write-Output 'Exclusive creation, collision, atomic publication and ownership checks passed'
