#include <cstdio>
#include <iostream>
#include <SDL2/SDL.h>
#include <cstdlib>
#include <climits>
#include <cstring>
#include <vector>
#include <cctype>
#include <string>
#include <set>
#include <map>
#include <fstream>
#include <sstream>
#include <algorithm>

#include "Vsnestang_top.h"
#include "Vsnestang_top_snestang_top.h"
#include "verilated.h"
//#include <verilated_vcd_c.h>
#include <verilated_fst_c.h>

#define TRACE_ON

using namespace std;

// See: https://projectf.io/posts/verilog-sim-verilator-sdl/
const int H_RES = 256;
const int V_RES = 224;		// E0

const int LCD_H_RES = 800;
const int LCD_V_RES = 480;

typedef struct Pixel {  // for SDL texture
    uint8_t a;  // transparency
    uint8_t b;  // blue
    uint8_t g;  // green
    uint8_t r;  // red
} Pixel;

Pixel screenbuffer[H_RES*V_RES];
Pixel lcdscreenbuffer[LCD_H_RES*LCD_V_RES];

bool trace = false;
// Default 10 million clock cycles
long long max_sim_time = 10000000LL;
long long start_trace_time = 0;

// Batch / debugging options
bool headless = false;          // -H: no SDL windows
int stop_frame = 0;             // -F N: exit after frame N (0 = never)
std::set<int> dump_frames;      // -d N[,M,A-B...]: write frame_N.bmp
int dump_every = 0;             // -e K: write every K-th frame
string dump_prefix = "frame_";  // -o PREFIX: output file prefix
std::map<int,int> joy_script;   // -j FILE: frame -> button mask

void usage() {
	printf("Usage: sim [-t] [-c T] [-H] [-F N] [-d LIST] [-e K] [-o PREFIX] [-j FILE] [+rom=F +romsize=N] [+sram=F]\n");
	printf("  -t       output trace file waveform.fst\n");
	printf("  -s T0    start tracing from time T0\n");
	printf("  -c T     limit simulate lenght to T time steps. T=0 means infinite.\n");
	printf("  -H       headless: no SDL windows\n");
	printf("  -F N     stop after frame N and exit\n");
	printf("  -d LIST  dump frames as BMP, e.g. 100,200,300-310\n");
	printf("  -e K     dump every K-th frame\n");
	printf("  -o P     BMP file prefix (default frame_)\n");
	printf("  -j FILE  joypad script: lines of '<frame> <buttons>', buttons separated by\n");
	printf("           '+' from B Y SELECT START UP DOWN LEFT RIGHT A X L R, or 'none'.\n");
	printf("           The buttons are held from that frame until the next line.\n");
	printf("  +rom=F +romsize=N   ROM hex file made by sfc2hex.py\n");
	printf("  +sram=F             battery save hex made by sfc2hex.py --srm\n");
}

// SNES 5-bit BGR555 -> 24-bit BMP, 256x224
void write_bmp(const string &fname, const uint16_t *buf, int w, int h) {
	FILE *fp = fopen(fname.c_str(), "wb");
	if (!fp) { printf("Cannot write %s\n", fname.c_str()); return; }
	int rowsize = w * 3;                    // 768, already 4-byte aligned
	uint32_t datasize = rowsize * h, filesize = 54 + datasize;
	uint8_t hdr[54] = {'B','M'};
	auto put32 = [&](int off, uint32_t v) { for (int i = 0; i < 4; i++) hdr[off+i] = (v >> (8*i)) & 0xff; };
	put32(2, filesize); put32(10, 54); put32(14, 40); put32(18, w); put32(22, h);
	hdr[26] = 1; hdr[28] = 24; put32(34, datasize);
	fwrite(hdr, 1, 54, fp);
	vector<uint8_t> row(rowsize);
	for (int y = h-1; y >= 0; y--) {        // BMP is bottom-up
		for (int x = 0; x < w; x++) {
			uint16_t c = buf[y*w+x];
			int r = c & 0x1f, g = (c >> 5) & 0x1f, b = (c >> 10) & 0x1f;
			row[x*3+0] = (b << 3) | (b >> 2);
			row[x*3+1] = (g << 3) | (g >> 2);
			row[x*3+2] = (r << 3) | (r >> 2);
		}
		fwrite(row.data(), 1, rowsize, fp);
	}
	fclose(fp);
	printf("Wrote %s\n", fname.c_str());
}

int button_mask(string s) {
	static const char *names[12] = {"B","Y","SELECT","START","UP","DOWN","LEFT","RIGHT","A","X","L","R"};
	transform(s.begin(), s.end(), s.begin(), ::toupper);
	if (s == "NONE" || s == "-") return 0;
	int mask = 0;
	stringstream ss(s);
	string b;
	while (getline(ss, b, '+')) {
		int i;
		for (i = 0; i < 12; i++) if (b == names[i]) break;
		if (i == 12) { printf("Unknown button: %s\n", b.c_str()); exit(1); }
		mask |= 1 << i;
	}
	return mask;
}

void load_joy_script(const char *fname) {
	ifstream in(fname);
	if (!in) { printf("Cannot open joypad script %s\n", fname); exit(1); }
	string line;
	while (getline(in, line)) {
		size_t hash = line.find('#');
		if (hash != string::npos) line = line.substr(0, hash);
		stringstream ss(line);
		int frame; string btn;
		if (!(ss >> frame)) continue;
		if (!(ss >> btn)) btn = "none";
		joy_script[frame] = button_mask(btn);
	}
	printf("Loaded %zu joypad script entries\n", joy_script.size());
}

void parse_frame_list(const char *s) {
	stringstream ss(s);
	string item;
	while (getline(ss, item, ',')) {
		size_t dash = item.find('-');
		if (dash == string::npos)
			dump_frames.insert(atoi(item.c_str()));
		else
			for (int i = atoi(item.substr(0, dash).c_str()); i <= atoi(item.substr(dash+1).c_str()); i++)
				dump_frames.insert(i);
	}
}

uint16_t rawbuffer[H_RES*V_RES];     // raw BGR555 for BMP dumps

VerilatedFstC *m_trace;
Vsnestang_top* top = new Vsnestang_top;

// split by spaces
vector<string> tokenize(string s);
long long parse_num(string s);
void trace_on();
void trace_off();

vluint64_t sim_time;
int main(int argc, char** argv, char** env) {
	Verilated::commandArgs(argc, argv);
	Vsnestang_top_snestang_top *snes = top->snestang_top;
	bool frame_updated = false;
	bool lcd_frame_updated = false;
	uint64_t start_ticks = SDL_GetPerformanceCounter();
	int frame_count = 0;

	// parse options
	for (int i = 1; i < argc; i++) {
		char *eptr;
		if (strcmp(argv[i], "-t") == 0) {
			trace = true;
			printf("Tracing ON\n");
		} else if (strcmp(argv[i], "-c") == 0 && i+1 < argc) {
			max_sim_time = strtoll(argv[++i], &eptr, 10); 
			if (max_sim_time == 0)
				printf("Simulating forever.\n");
			else
				printf("Simulating %lld steps\n", max_sim_time);
		} else if (strcmp(argv[i], "-s") == 0 && i+1 < argc) {
			start_trace_time = strtoll(argv[++i], &eptr, 10);
			printf("Start tracing from %lld\n", start_trace_time);
		} else if (strcmp(argv[i], "-H") == 0) {
			headless = true;
		} else if (strcmp(argv[i], "-F") == 0 && i+1 < argc) {
			stop_frame = atoi(argv[++i]);
		} else if (strcmp(argv[i], "-d") == 0 && i+1 < argc) {
			parse_frame_list(argv[++i]);
		} else if (strcmp(argv[i], "-e") == 0 && i+1 < argc) {
			dump_every = atoi(argv[++i]);
		} else if (strcmp(argv[i], "-o") == 0 && i+1 < argc) {
			dump_prefix = argv[++i];
		} else if (strcmp(argv[i], "-j") == 0 && i+1 < argc) {
			load_joy_script(argv[++i]);
		} else if (argv[i][0] == '+') {
			// plusargs are read by the Verilog ($value$plusargs)
		} else {
			printf("Unrecognized option: %s\n", argv[i]);
			usage();
			exit(1);
		}
	}

    SDL_Window*   sdl_window   = NULL;
    SDL_Renderer* sdl_renderer = NULL;
    SDL_Texture*  sdl_texture  = NULL;
    SDL_Window*   sdl_lcd_window   = NULL;
    SDL_Renderer* sdl_lcd_renderer = NULL;
    SDL_Texture*  sdl_lcd_texture  = NULL;

  if (!headless) {
    if (SDL_Init(SDL_INIT_VIDEO) < 0) {
        printf("SDL init failed.\n");
        return 1;
    }


    sdl_window = SDL_CreateWindow("snestang", SDL_WINDOWPOS_CENTERED,
        SDL_WINDOWPOS_CENTERED, H_RES*2, V_RES*2, SDL_WINDOW_SHOWN);
    if (!sdl_window) {
        printf("Window creation failed: %s\n", SDL_GetError());
        return 1;
    }
    sdl_renderer = SDL_CreateRenderer(sdl_window, -1,
        SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!sdl_renderer) {
        printf("Renderer creation failed: %s\n", SDL_GetError());
        return 1;
    }

    sdl_texture = SDL_CreateTexture(sdl_renderer, SDL_PIXELFORMAT_RGBA8888,
        SDL_TEXTUREACCESS_TARGET, H_RES, V_RES);
    if (!sdl_texture) {
        printf("Texture creation failed: %s\n", SDL_GetError());
        return 1;
    }


#ifdef SIM_LCD
    sdl_lcd_window = SDL_CreateWindow("snestang lcd", SDL_WINDOWPOS_CENTERED,
        SDL_WINDOWPOS_CENTERED, LCD_H_RES*2, LCD_V_RES*2, SDL_WINDOW_SHOWN);
    if (!sdl_lcd_window) {
        printf("Window creation failed: %s\n", SDL_GetError());
        return 1;
    }
    sdl_lcd_renderer = SDL_CreateRenderer(sdl_lcd_window, -1,
        SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!sdl_lcd_renderer) {
        printf("Renderer creation failed: %s\n", SDL_GetError());
        return 1;
    }

    sdl_lcd_texture = SDL_CreateTexture(sdl_lcd_renderer, SDL_PIXELFORMAT_RGBA8888,
        SDL_TEXTUREACCESS_TARGET, LCD_H_RES, LCD_V_RES);
    if (!sdl_lcd_texture) {
        printf("Texture creation failed: %s\n", SDL_GetError());
        return 1;
    }

#endif
  }
  if (stop_frame) max_sim_time = 0;     // run until the frame limit

	//VerilatedVcdC *m_trace;
	if (trace)
		trace_on();

	int audio_ready_r = 0;
	FILE *f = fopen("snes.aud", "w");
	long long samples = 0;
	bool done = false;

	while (!done) {
		bool sys_clk_change = true;
		bool lcd_clk_change = true;
		vluint64_t last_sys_time = sim_time;
		vluint64_t last_lcd_time = sim_time;
		while (max_sim_time == 0 || sim_time < max_sim_time) {
			bool sim_this_time = false;
			// if(sim_time % 3875 == 0) {
			if(sys_clk_change) {
				top->sys_clk ^= 1;
				sim_this_time = true;
			}
			// if(sim_time % 16026 == 0){
#ifdef SIM_LCD
			if(lcd_clk_change) {
				top->lcd_clk ^= 1;
				sim_this_time = true;
			}
#endif
			if(sim_this_time) {
				top->eval(); 
				if (trace && sim_time >= start_trace_time)
					m_trace->dump(sim_time);

				// collect audio sample
				if (snes->audio_ready && audio_ready_r == 0) {
					short ar, al;
					ar = snes->audio_r;
					al = snes->audio_l;			
					fwrite(&ar, sizeof(ar), 1, f);
					fwrite(&al, sizeof(al), 1, f);
					samples ++;
					if (samples % 1000 == 0)
						printf("%lld samples\n", samples);
					// printf("%hd %hd\n", top->spcplayer_top->audio_l, top->spcplayer_top->audio_r);
				}
				audio_ready_r = snes->audio_ready;

				if(sys_clk_change) {
					if (snes->dotclk >= 0 && snes->y_out < V_RES && (snes->x_out >> 1) < H_RES) {
						Pixel* p = &screenbuffer[snes->y_out*H_RES + (snes->x_out >> 1)];
						int rgb = snes->rgb_out;
						rawbuffer[snes->y_out*H_RES + (snes->x_out >> 1)] = rgb;
						p->a = 0xFF;  // transparency
						p->b = (rgb >> 10) << 3;		// convert 5-bit BGR to 8-bit RGB
						p->g = ((rgb >> 5) & 0x1f) << 3;
						p->r = (rgb & 0x1f) << 3;
						// if(snes->y_out != 0)
							// printf("Placed pixel %d, %d: %x\n", snes->x_out, snes->y_out, snes->rgb_out);
					}		

					// update texture once per frame (in blanking)
					if (snes->y_out == V_RES) {
						if (!frame_updated) {
							frame_updated = true;
							if (!headless) {
								// check for quit event
								SDL_Event e;
								if (SDL_PollEvent(&e)) {
									if (e.type == SDL_QUIT) {
										break;
									}
								}
								SDL_UpdateTexture(sdl_texture, NULL, screenbuffer, H_RES*sizeof(Pixel));
								SDL_RenderClear(sdl_renderer);
								SDL_RenderCopy(sdl_renderer, sdl_texture, NULL, NULL);
								SDL_RenderPresent(sdl_renderer);
							}
							frame_count++;

							if (dump_frames.count(frame_count) || (dump_every && frame_count % dump_every == 0)) {
								char fn[64];
								snprintf(fn, sizeof(fn), "%05d.bmp", frame_count);
								write_bmp(dump_prefix + fn, rawbuffer, H_RES, V_RES);
							}
							auto js = joy_script.find(frame_count);
							if (js != joy_script.end()) {
								snes->sim_joy1 = js->second;
								printf("Frame %d: joypad = %03x\n", frame_count, js->second);
							}
							if (frame_count % 10 == 0) {
								printf("Frame #%d (%.1f s)\n", frame_count,
									(double)(SDL_GetPerformanceCounter()-start_ticks)/SDL_GetPerformanceFrequency());
								fflush(stdout);
							}
							if (stop_frame && frame_count >= stop_frame) {
								done = true;
								break;
							}
						}
					} else
						frame_updated = false;
				}
#ifdef SIM_LCD
				int32_t lcd_y = snes->lcd_y_out - 3 - 29;
				int32_t lcd_x = snes->lcd_x_out - 48 - 40;
				if(lcd_clk_change && snes->lcd_clk == 0){
					int lcd_de = snes->lcd_de_int;
					if(lcd_de == 1) {
					// if(lcd_y >= 0 && lcd_y < LCD_V_RES && lcd_x >= 0 && lcd_x < LCD_H_RES) {
					// if (snes->lcd_de == 1) {
						// assumes lcd_x and lcd_y will be positive
						// since we're past the blanking interval(s)
						Pixel* plcd = &lcdscreenbuffer[lcd_y*LCD_H_RES + lcd_x];
						int rgblcd = snes->lcd_data_int;
						plcd->a = 0xFF;
						plcd->b = (rgblcd >> 16)&0xFF;
						plcd->g = (rgblcd >> 8)&0xFF;
						plcd->r = (rgblcd) & 0xFF;
						// int lcd_de = snes->lcd_de_int;
						// printf("lcd_de: %d  ",lcd_de);
						// printf("Placed pixel %d, %d: %x\n", snes->lcd_x_out, snes->lcd_y_out, rgblcd);
					}
				}
				if(!headless && lcd_y == LCD_V_RES) {
					if(!lcd_frame_updated) {
						SDL_Event elcd;
						if(SDL_PollEvent(&elcd)) {
							if(elcd.type == SDL_QUIT) {
								break;
							}
						}
						lcd_frame_updated = true;
						SDL_UpdateTexture(sdl_lcd_texture, NULL, lcdscreenbuffer, LCD_H_RES*sizeof(Pixel));
						SDL_RenderClear(sdl_lcd_renderer);
						SDL_RenderCopy(sdl_lcd_renderer, sdl_lcd_texture, NULL, NULL);
						SDL_RenderPresent(sdl_lcd_renderer);
						printf("LCD frame!\n");
					}
				} else
					lcd_frame_updated = false;
#endif
			}
			sys_clk_change = false;
			lcd_clk_change = false;
			vluint64_t next_sys_time = last_sys_time + 3875;
#ifdef SIM_LCD
			vluint64_t next_lcd_time = last_lcd_time + 16026;
#else
			vluint64_t next_lcd_time = ~(vluint64_t)0;    // LCD clock not simulated
#endif
			if(next_sys_time == next_lcd_time) {
				sim_time = next_sys_time;
				sys_clk_change = true;
				lcd_clk_change = true;
				last_sys_time = sim_time;
				last_lcd_time = sim_time;
			}
			else if(next_sys_time < next_lcd_time) {
				sim_time = next_sys_time;
				sys_clk_change = true;
				last_sys_time = sim_time;
			}
			else {
				sim_time = next_lcd_time;
				lcd_clk_change = true;
				last_lcd_time = sim_time;
			}
			// sim_time+=3875;
		}	

		printf("Simulation done, time=%lu\n", sim_time);
		if (done || headless) break;
		printf("Choose: (S)imulate, (E)nd, (T)race On, or (O)ff\n");
		printf("  s 100m - simulate 100 million clock cycles\n");
		printf("  s 0    - simulate forever\n");
		printf("  s      - simulate 10 million clock cycles\n");
		do {
			string line;
			std::getline(cin, line);
			vector<string> ss = tokenize(line);
			if (ss.size() == 0) continue;
		    transform(ss[0].begin(), ss[0].end(), ss[0].begin(), ::tolower); 
			if (ss[0] == "s" || ss[0] == "simulate") {
				long long cycles = 10000000LL;
				if (ss.size() > 1) {
					cycles = parse_num(ss[1]);
					if (cycles == -1) {
						cout << "Cannot parse number: " << ss[1] << endl;
						continue;
					}
				}
				max_sim_time += cycles;
				break;
			} else if (ss[0] == "e" || ss[0] == "end") {
				done = true;
				break;
			} else if (ss[0] == "t" || ss[0] == "trace") {
				cout << "trace on" << endl;
				trace_on();
			} else if (ss[0] == "o" || ss[0] == "off") {
				cout << "trace off" << endl;
				trace_off();
			}
		} while (1);
	}

	fclose(f);
	printf("Audio output to snes.aud done.\n");

	if (m_trace)
		m_trace->close();
	top->final();       // run Verilog final blocks
	delete top;

    // calculate frame rate
    uint64_t end_ticks = SDL_GetPerformanceCounter();
    double duration = ((double)(end_ticks-start_ticks))/SDL_GetPerformanceFrequency();
    double fps = (double)frame_count/duration;
    printf("Frames per second: %.1f. Total frames=%d\n", fps, frame_count);	

  if (!headless) {
    SDL_DestroyTexture(sdl_texture);
    SDL_DestroyRenderer(sdl_renderer);
    SDL_DestroyWindow(sdl_window);

#ifdef SIM_LCD
    SDL_DestroyTexture(sdl_lcd_texture);
    SDL_DestroyRenderer(sdl_lcd_renderer);
    SDL_DestroyWindow(sdl_lcd_window);
#endif
    SDL_Quit();
  }

	return 0;
}

bool is_space(char c) {
	return c == ' ' || c == '\t';
}

vector<string> tokenize(string s) {
	string w;
	vector<string> r;

	for (int i = 0; i < s.size(); i++) {
		char c = s[i];
		if (is_space(c) && w.size() > 0) {
			r.push_back(w);
			w = "";
		}
		if (!is_space(c))
			w += c;
	}
	if (w.size() > 0)
		r.push_back(w);
	return r;
}

// parse something like 100m or 10k
// return -1 if there's an error
long long parse_num(string s) {
	long long times = 1;
	if (s.size() == 0)
		return -1;
	char last = tolower(s[s.size()-1]);
	if (last >= 'a' && last <= 'z') {
		s = s.substr(0, s.size()-1);
		if (last == 'k')
		 	times = 1000LL;
		else if (last == 'm')
			times = 1000000LL;
		else if (last == 'g')
			times = 1000000000LL;
		else 
			return -1;
	}
	return atoll(s.c_str()) * times;
}

void trace_on() {
	if (!m_trace) {
		//m_trace = new VerilatedVcdC;
		//m_trace->open("waveform.vcd");
		m_trace = new VerilatedFstC;
		top->trace(m_trace, 5);
		Verilated::traceEverOn(true);
		m_trace->open("waveform.fst");
	}
}

void trace_off() {
	if (m_trace) {
		top->trace(m_trace, 0);
	}
}
