; ملف تسطيب برنامج الشحن الآلي لـ WE (Inno Setup) — بيتبني في GitHub Actions
#define AppVer GetEnv("AGENT_VERSION")
[Setup]
AppName=Master WE Auto-Charge
AppId={{8F1C2A7E-5B3D-4E6A-9C1F-2D7E4B8A6C10}
AppVerName=Master WE Auto-Charge {#AppVer}
AppVersion={#AppVer}
AppPublisher=Master
DefaultDirName={autopf}\MasterWE
DefaultGroupName=Master WE
OutputDir=..\out
OutputBaseFilename=MasterWE-Setup
PrivilegesRequired=admin
ArchitecturesInstallIn64BitMode=x64compatible
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes
CloseApplications=force
SetupLogging=yes

[Files]
Source: "..\dist\MasterWE\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\تشغيل برنامج الشحن"; Filename: "{app}\MasterWE.exe"
Name: "{group}\إعدادات الشحن الآلي"; Filename: "{app}\MasterWE.exe"; Parameters: "--setup"
Name: "{group}\سجل الشحن الآلي"; Filename: "{localappdata}\MasterWE\agent.log"

[Run]
; ظبط الجهاز (السليب + التشغيل مع دخول الويندوز + المتصفح لو كروم مش موجود)
Filename: "{app}\MasterWE.exe"; Parameters: "--install"; StatusMsg: "بجهّز الجهاز..."; Flags: runhidden waituntilterminated
; شاشة الإعداد (مفتاح الربط، حساب WE، الكروت، الدخول الأوتوماتيك)
Filename: "{app}\MasterWE.exe"; Parameters: "--setup"; Description: "افتح شاشة الإعداد"; Flags: postinstall waituntilterminated runasoriginaluser
; تشغيل البرنامج
Filename: "{app}\MasterWE.exe"; Description: "شغّل برنامج الشحن"; Flags: postinstall nowait runasoriginaluser

[UninstallRun]
Filename: "{app}\MasterWE.exe"; Parameters: "--install --uninstall"; Flags: runhidden; RunOnceId: "RemoveTask"
Filename: "taskkill"; Parameters: "/F /IM MasterWE.exe"; Flags: runhidden; RunOnceId: "KillAgent"
