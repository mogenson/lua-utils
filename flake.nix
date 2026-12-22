{
  description = "LuaJIT development environment for lua-utils";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    lua-async.url = "github:mogenson/lua-async";
    luajit-libuv.url = "github:mogenson/luajit-libuv";
    luajit-libcurl.url = "github:mogenson/luajit-libcurl";
    luajit-objc.url = "github:mogenson/luajit-objc";
    luajit-webserver.url = "github:mogenson/luajit-webserver";
  };

  outputs =
    {
      self,
      nixpkgs,
      lua-async,
      luajit-libuv,
      luajit-libcurl,
      luajit-objc,
      luajit-webserver,
    }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          pl-definitions = pkgs.fetchFromGitHub {
            owner = "goldenstein64";
            repo = "pl-definitions";
            rev = "bb653648e5f15eb5a69587ecacb8e7b671e0d258";
            sha256 = "0nwsy2a4vfh3159klr645f0dn7pvbh4xs5dzy8v2ac9zhl3s2vlh";
          };

          json-lua = pkgs.luajit.pkgs.buildLuaPackage {
            pname = "json-lua";
            version = "0.1.2";
            src = pkgs.fetchFromGitHub {
              owner = "rxi";
              repo = "json.lua";
              rev = "v0.1.2";
              hash = "sha256-JSKMxF5NSHW3QaELFPWm1sx7kHmOXEPsUkM3i/px7Gk=";
            };
            dontBuild = true;
            installPhase = ''
              runHook preInstall
              install -Dm644 json.lua $out/share/lua/${pkgs.luajit.luaversion}/json.lua
              runHook postInstall
            '';
          };

          lua = pkgs.luajit.withPackages (
            p:
            [
              p.busted
              p.penlight
              json-lua
              lua-async.packages.${system}.default
              luajit-libuv.packages.${system}.default
              luajit-libcurl.packages.${system}.default
              luajit-webserver.packages.${system}.default
            ]
            ++ pkgs.lib.optional (system == "aarch64-darwin") luajit-objc.packages.${system}.default
          );
          libPath = pkgs.lib.makeLibraryPath [
            pkgs.curl
            pkgs.libuv
          ];
        in
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.curl
              pkgs.libuv
              lua
              pkgs.lua-language-server
            ];

            shellHook = ''
              export DYLD_LIBRARY_PATH="${libPath}''${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
              export LD_LIBRARY_PATH="$DYLD_LIBRARY_PATH"

              mkdir -p definitions
              ln -sfn ${pl-definitions}/library/pl definitions/pl

              mkdir -p .direnv/lua-libs
              ln -sfn ${lua-async.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/async.lua .direnv/lua-libs/async.lua
              ln -sfn ${luajit-libuv.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/libuv.lua .direnv/lua-libs/libuv.lua
              ln -sfn ${luajit-libcurl.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/libcurl.lua .direnv/lua-libs/libcurl.lua
              ln -sfn ${luajit-webserver.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/webserver .direnv/lua-libs/webserver
              ${pkgs.lib.optionalString (system == "aarch64-darwin") "ln -sfn ${luajit-objc.packages.${system}.default}/share/lua/${pkgs.luajit.luaversion}/objc.lua .direnv/lua-libs/objc.lua"}

              echo "Using LuaJIT version: $(luajit -v) with lib path: $DYLD_LIBRARY_PATH"
            '';
          };
        }
      );
    };
}
