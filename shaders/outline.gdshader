shader_type canvas_item;

uniform vec4 line_color : source_color = vec4(1.0);
uniform float line_thickness : hint_range(0, 10) = 1.0;
uniform float margin_size : hint_range(0, 10) = 0.05;
uniform sampler2D noise;
uniform vec2 direction = vec2(1, 1);
uniform float speed = 100.00;


void fragment() {
	float margin_width = margin_size/max(TEXTURE_PIXEL_SIZE.x,TEXTURE_PIXEL_SIZE.y);
	vec2 size = TEXTURE_PIXEL_SIZE;
	vec2 dist_vec;
	for (int ii = 0; ii<2; ii++){
		dist_vec[ii] = margin_width*size[ii] - min(UV[ii], 1.0 - UV[ii]);
	}
	float max_dist = max(dist_vec.x/size.x, dist_vec.y/size.y);
	float min_dist = min(dist_vec.x/size.x, dist_vec.y/size.y);
	vec4 color = line_color;
	if(max_dist>0.00){
		color.a = pow(1.0-max_dist/margin_width,10.0);
		vec4 blend = texture(noise, UV + ( direction * speed * TIME));
		color.a = clamp(0.2+color.a + blend[2],0.0,1.0);
	}
	else{
		color.a = 0.0;
	}
	COLOR = color;
}