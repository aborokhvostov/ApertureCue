#ifndef PackageDir
  #error Pass /DPackageDir with the verified Windows package directory
#endif

[Setup]
AppId={{0C438430-B94A-40EA-AE61-CE9A746173BD}
AppName=ApertureCue
AppVersion=0.1.0-preview.3
AppPublisher=ApertureCue contributors
AppPublisherURL=https://github.com/aborokhvostov/ApertureCue
DefaultDirName={localappdata}\Programs\ApertureCue
DefaultGroupName=ApertureCue
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\ApertureCue.exe
OutputBaseFilename=ApertureCue-windows-x64-setup
DisableProgramGroupPage=yes
WizardStyle=modern
Compression=lzma2/fast
SolidCompression=yes
LicenseFile={#PackageDir}\LICENSE-ApertureCue.txt

[Files]
Source: "{#PackageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\ApertureCue"; Filename: "{app}\ApertureCue.exe"; WorkingDir: "{app}"
