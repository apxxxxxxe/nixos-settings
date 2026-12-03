#version 330
// qtile のタイトルバーとクライアントを「1枚のウィンドウ」に見せるため、
// 上の角だけ（ROUND_TOP）または下の角だけ（ROUND_BOTTOM）を丸める。
// picom の corner-radius は影の形にだけ使い、本体の角丸はここで行う。
in vec2 texcoord;
uniform sampler2D tex;
uniform float opacity;
uniform float dim;
uniform bool invert_color;
uniform float corner_radius;
uniform vec2 effective_size;

vec4 window_shader() {
    vec2 texsize = textureSize(tex, 0);
    vec4 c = texture2D(tex, texcoord / texsize, 0);

    // default_post_processing は四隅すべてを丸めてしまうので自前で行う
    if (invert_color) c = vec4(c.a - c.rgb, c.a);
    c.rgb *= 1.0 - dim;
    c *= opacity;

    float r = corner_radius;
    if (r > 0.0) {
        vec2 p = texcoord;
        vec2 size = effective_size;
#ifdef ROUND_TOP
        bool in_band = p.y < r;
        float cy = r;
#else
        bool in_band = p.y > size.y - r;
        float cy = size.y - r;
#endif
        if (in_band && (p.x < r || p.x > size.x - r)) {
            float cx = p.x < r ? r : size.x - r;
            float d = length(p - vec2(cx, cy));
            c *= clamp(r - d + 0.5, 0.0, 1.0);
        }
    }
    return c;
}
