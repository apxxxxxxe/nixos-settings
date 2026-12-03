# マイク入力のノイズ除去 (PipeWire filter-chain)
#
# target (物理マイクの node.name) の入力にノイズ除去をかけた仮想マイク
# "mic_denoise_source" を作り、既定の入力にする。
# Discord などは入力デバイスを「Default」のままにし、アプリ側のノイズ抑制は切る。
#
# - target が無いとき (マイクを抜いたとき) は別の入力に切り替えず無音になる。
#   キャプチャボードなどの音が通話に流れるのを防ぐため
# - target の node.name は `pactl list short sources` で確認する
# - controls には LADSPA のポート名をそのまま書く。エンジンの既定値に上書きされる。
#   ポート名と範囲は `nix shell nixpkgs#ladspa-sdk -c analyseplugin <.so>` で確認できる
#
# 設定例 (local.nix):
#   services.micDenoise = {
#     enable = true;
#     target = "alsa_input.usb-Shure_Inc_Shure_MV6_...-01.mono-fallback";
#     controls."Attenuation Limit (dB)" = 40;
#   };
{ config, lib, pkgs, ... }:

let
  cfg = config.services.micDenoise;

  engines = {
    deepfilternet = {
      description = "DeepFilterNet";
      plugin = "${pkgs.deepfilternet}/lib/ladspa/libdeep_filter_ladspa.so";
      label = "deep_filter_mono";
      # プラグインの既定値のまま (Attenuation Limit (dB) = 100: ノイズを削れるだけ削る)
      controls = { };
    };
    rnnoise = {
      description = "RNNoise";
      plugin = "${pkgs.rnnoise-plugin}/lib/ladspa/librnnoise_ladspa.so";
      label = "noise_suppressor_mono";
      controls = {
        "VAD Threshold (%)" = 50.0;
        "VAD Grace Period (ms)" = 150;
        "Retroactive VAD Grace (ms)" = 0;
      };
    };
  };

  engine = engines.${cfg.engine};

  filterChain = {
    "context.modules" = [
      {
        name = "libpipewire-module-filter-chain";
        args = {
          "node.description" = "Noise Canceling source (${engine.description})";
          "media.name" = "Noise Canceling source (${engine.description})";
          "audio.rate" = 48000;
          "audio.channels" = 1;
          "audio.position" = [ "MONO" ];

          "filter.graph" = {
            nodes = [
              {
                type = "ladspa";
                name = "denoise";
                inherit (engine) plugin label;
                control = engine.controls // cfg.controls;
              }
            ];
          };

          "capture.props" = {
            "node.name" = "capture.mic_denoise_source";
            "target.object" = cfg.target;
            # target が無いときに別の入力 (キャプチャボードなど) へつながないようにする
            "node.dont-fallback" = true;
            # 仮想マイクが使われていないときは物理マイクを起こさない
            "node.passive" = true;
            "stream.dont-remix" = true;
          };

          "playback.props" = {
            "node.name" = "mic_denoise_source";
            "media.class" = "Audio/Source";
            # 物理マイク (ALSA は 2000 前後) より高くして既定の入力にする
            "priority.session" = 10000;
            "priority.driver" = 10000;
          };
        };
      }
    ];
  };
in
{
  options.services.micDenoise = {
    enable = lib.mkEnableOption "PipeWire filter-chain によるマイク入力のノイズ除去";

    engine = lib.mkOption {
      type = lib.types.enum (lib.attrNames engines);
      default = "deepfilternet";
      description = "ノイズ除去に使う LADSPA プラグイン";
    };

    target = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "alsa_input.usb-Shure_Inc_Shure_MV6_MV6_6-...-01.mono-fallback";
      description = "ノイズ除去をかける物理マイクの node.name (マシン固有なので local.nix で指定する)";
    };

    controls = lib.mkOption {
      type = lib.types.attrsOf (lib.types.either lib.types.int lib.types.float);
      default = { };
      example = { "Attenuation Limit (dB)" = 40; };
      description = "LADSPA のコントロール値。エンジンの既定値に上書きされる";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        # 既定の入力に追従させると、既定の入力である仮想マイク自身を取り込みかねないので必須にする
        assertion = cfg.target != null;
        message = "services.micDenoise.target に物理マイクの node.name を指定してください (pactl list short sources)";
      }
    ];

    services.pipewire.extraConfig.pipewire."99-mic-denoise" = filterChain;
  };
}
