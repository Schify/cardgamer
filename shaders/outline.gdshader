shader_type canvas_item;

uniform vec4 line_color : source_color = vec4(1.0);
uniform float line_thickness : hint_range(0, 10) = 1.0;
uniform float margin_size : hint_range(0, 10) = 0.15;
uniform sampler2D noise;
uniform vec2 direction = vec2(0.5, -.5);
uniform float speed : hint_range(1e-8, 1e-1)= 50e-3;
uniform float noise_offset = 0.0;


void fragment() {
	float margin_width = margin_size/max(TEXTURE_PIXEL_SIZE.x,TEXTURE_PIXEL_SIZE.y);
	vec2 size = TEXTURE_PIXEL_SIZE;
	vec2 dist_vec;
	for (int ii = 0; ii<2; ii++){
		dist_vec[ii] = margin_width - min(UV[ii], 1.0 - UV[ii])/size[ii];
	}
	float max_dist = max(dist_vec.x, dist_vec.y);
	float min_dist = min(dist_vec.x, dist_vec.y);
	
	vec4 color = line_color;
	vec2 noise_pos = (UV+200.0*noise_offset)/20.0  - ( direction *(speed) * (1.0+noise_offset/2.0) * TIME);
	noise_pos.x = mod(noise_pos.x, 1.0);
	noise_pos.y = mod(noise_pos.y, 1.0);
	vec4 blend = texture(noise, noise_pos);
	if(max_dist>0.00){
		color.rb = vec2(0.2,0.2);
		color.a = -1e-5+exp(0.5-3.0*max_dist/margin_width);
		//color.a = 1.0-0.5*color.a;
		color.a = color.a*(0.2*color.a+10.0*blend[0]*blend[0]*blend[0]);
		if (color.a<0.2){
			//color.rgb=vec3(1.0,0.0,1.0);
			color.a=0.1*color.a;
		}else
		{
			color.a=clamp(0.1+color.a,0.0,1.0);
		}
	}
	else{
		color.a = 0.0;
		//color.rgb =  blend.rgb;
	}
	COLOR = color;
}