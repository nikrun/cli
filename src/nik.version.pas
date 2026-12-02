unit nik.version;

{$mode objfpc}{$H+}

{ The version of nik. It comes from the generated unit nikmanifest ('version' of nik.yaml or the
  --build-version tag), which also links the Windows resource (icon, file properties) into nik.exe. }

interface

uses
  nikmanifest;

const
  NIK_VERSION = ProjectVersion;

implementation

end.