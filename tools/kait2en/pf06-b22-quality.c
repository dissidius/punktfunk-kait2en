/* Score only real decoded pictures against their original input indexes. */
#define main pf06_probe_main
#include "pf06-v4l2-sidecar-b22.c"
#undef main
#include <math.h>
int main(int argc, char **argv) {
    if (argc != 2) return 1;
    FILE *map=fopen(argv[1],"r");
    if (!map) return 1;
    static uint8_t reference[WIDTH*HEIGHT*3/2], decoded[sizeof(reference)];
    uint64_t total=0;
    unsigned next, pictures=0;
    int state=fscanf(map,"%u",&next);
    if (state!=1) return 1;
    puts("frame\ty_sse");
    for (unsigned i=0;i<PRESSURE_FRAMES;++i) {
        detail(reference,i); /* Advance generator even for dropped inputs. */
        if (state!=1) continue;
        if (next<i) return 1;
        if (i!=next) continue;
        if (fread(decoded,1,sizeof(decoded),stdin)!=sizeof(decoded)) return 1;
        uint64_t sse=0;
        for(unsigned j=0;j<WIDTH*HEIGHT;++j) {
            int delta=(int)reference[j]-decoded[j];
            sse+=(unsigned)(delta*delta);
        }
        total+=sse;
        ++pictures;
        printf("%u\t%" PRIu64 "\n",i,sse);
        state=fscanf(map,"%u",&next);
        if (state==0) return 1;
    }
    if (state!=EOF || ferror(map) || !pictures || getchar()!=EOF || ferror(stdin)) return 1;
    if (fclose(map)) return 1;
    printf("# pictures=%u y_psnr_db=%.3f\n",pictures,total?10.0*log10(65025.0*WIDTH*HEIGHT*pictures/total):INFINITY);
    return 0;
}
