# yaskkserv2: Google CGI API for Japanese Input に対応した skkserv
# リリースタグ (0.1.7) より新しい main のコミットを使う
{ lib, rustPlatform, fetchFromGitHub, pkg-config, openssl }:

rustPlatform.buildRustPackage rec {
  pname = "yaskkserv2";
  version = "0.1.8-unstable-2026-10-03";

  src = fetchFromGitHub {
    owner = "wachikun";
    repo = "yaskkserv2";
    rev = "08aabbc91a39c67ff2562b29f92c2a274bd0394b";
    hash = "sha256-3jkB0I+Xp6OA3eQ/Nh6Sqr8DIF2LNpdHFWNLTZN9iYU=";
  };

  cargoLock.lockFile = "${src}/Cargo.lock";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ openssl ];

  cargoBuildFlags = [ "--bin" "yaskkserv2" "--bin" "yaskkserv2_make_dictionary" ];

  # テストは辞書のダウンロードにネットワークを使う
  doCheck = false;

  meta = {
    description = "Yet Another Skkserv 2";
    homepage = "https://github.com/wachikun/yaskkserv2";
    license = with lib.licenses; [ mit asl20 ];
    mainProgram = "yaskkserv2";
    platforms = lib.platforms.unix;
  };
}
