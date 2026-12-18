shader_type canvas_item;

// Transparent padding in pixels on each side
uniform float margin_px = 4.0;

varying vec2 padded_uv;

void vertex() {
	// TEXTURE_PIXEL_SIZE is (1.0 / width, 1.0 / height) in Godot 4
	vec2 tex_size = 1.0 / TEXTURE_PIXEL_SIZE;
	vec2 scale = (tex_size + vec2(margin_px * 2.0)) / tex_size;

	// Push vertices outward around the quad center
	VERTEX = (UV - 0.5) * tex_size * scale;

	// Remap UV so [0..1] stays on the card and outside [0..1] becomes the margin
	padded_uv = (UV - 0.5) * scale + 0.5;
}

void fragment() {
	if (padded_uv.x < 0.0 || padded_uv.x > 1.0 || padded_uv.y < 0.0 || padded_uv.y > 1.0) {
		COLOR = vec4(0.0);
	} else {
		// Replace this line with your dynamic shape mask if you clip corners in-shader
		COLOR = texture(TEXTURE, padded_uv) * COLOR;
	}
}
