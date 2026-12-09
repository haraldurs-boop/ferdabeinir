/* abp2webkit (C port of browser/wayland/abp2webkit.py, 2 Dec): Adblock Plus filter lists -> WebKit/Safari
 * content-blocker JSON, so the router can rebuild the browser's filter store without python.
 *   abp2webkit [--merge base.json] out.json list1.txt [list2.txt ...]
 * Conservative on purpose (one rule WebKit cannot compile fails the whole list): regex rules, exceptions,
 * procedural cosmetics and unknown options are skipped. Same rules as the python version; the output is one
 * rule per line (the python one is a single line) and --merge copies the base array minified.
 * Exit 0 = written; 1 = a file could not be read / the base is not a JSON array. Prints a summary line. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

static FILE *out; static long nrules;

static void jstr(const char *s)   /* JSON string (input is ASCII after the character-class checks) */
{
    fputc('"', out);
    for (; *s; s++) {
        unsigned char c = *s;
        if (c == '"' || c == '\\') { fputc('\\', out); fputc(c, out); }
        else if (c < 0x20) fprintf(out, "\\u%04x", c);
        else fputc(c, out);
    }
    fputc('"', out);
}
static void sep(void) { fputs(nrules++ ? ",\n" : "", out); }

static int in_set(int c, const char *set) { return c && strchr(set, c) != NULL; }

/* domains(): "a.com,~b.com" -> include/exclude lists, as "*a.com" strings. Returns 0 if anything is odd. */
typedef struct { char **v; int n; } List;
static void list_free(List *l) { for (int i = 0; i < l->n; i++) free(l->v[i]); free(l->v); l->v = NULL; l->n = 0; }
static void list_add(List *l, const char *s) { l->v = realloc(l->v, (l->n + 1) * sizeof *l->v); l->v[l->n++] = strdup(s); }

static int domains(const char *spec, char sepc, List *inc, List *exc)
{
    const char *p = spec;
    for (;;) {
        const char *e = strchr(p, sepc); size_t n = e ? (size_t)(e - p) : strlen(p);
        char d[512]; if (n >= sizeof d) return 0;
        memcpy(d, p, n); d[n] = 0;
        char *a = d; while (*a && isspace((unsigned char)*a)) a++;
        char *z = a + strlen(a); while (z > a && isspace((unsigned char)z[-1])) *--z = 0;
        for (char *q = a; *q; q++) *q = tolower((unsigned char)*q);
        if (!*a) return 0;
        int neg = *a == '~'; char *name = a + neg;
        if (!*name) return 0;
        for (char *q = name; *q; q++) if (!isalnum((unsigned char)*q) && *q != '.' && *q != '-') return 0;
        if ((unsigned char)*name >= 0x80) return 0;
        char buf[520]; snprintf(buf, sizeof buf, "*%s", name);
        list_add(neg ? exc : inc, buf);
        if (!e) break;
        p = e + 1;
    }
    return 1;
}

static void put_list(const char *key, List *l)
{
    jstr(key); fputc(':', out); fputc('[', out);
    for (int i = 0; i < l->n; i++) { if (i) fputc(',', out); jstr(l->v[i]); }
    fputc(']', out);
}

static void url_filter(const char *pat, char *o)   /* o must hold 8*strlen+64 */
{
    *o = 0;
    if (pat[0] == '|' && pat[1] == '|') { strcpy(o, "^[^:]+://+([^:/]+\\.)?"); pat += 2; }
    else if (pat[0] == '|') { strcpy(o, "^"); pat += 1; }
    size_t n = strlen(pat); int tail = n && pat[n - 1] == '|'; if (tail) n--;
    o += strlen(o);
    for (size_t i = 0; i < n; i++) {
        char c = pat[i];
        if (c == '*') { *o++ = '.'; *o++ = '*'; }
        else if (c == '^') { memcpy(o, "[/:?=&]", 7); o += 7; }
        else if (strchr(".+?()[]{}\\$|", c)) { *o++ = '\\'; *o++ = c; }
        else *o++ = c;
    }
    if (tail) *o++ = '$';
    *o = 0;
}

static int starts(const char *s, const char *p) { return strncmp(s, p, strlen(p)) == 0; }

static void cosmetic(char *line, char *hash)
{
    char *sel = hash + 2; *hash = 0; char *dom = line;
    size_t sl = strlen(sel);
    if (!sl || sl > 300) return;
    for (char *q = sel; *q; q++)   /* SAFE_SEL: no pseudo-classes at all */
        if (!isalnum((unsigned char)*q) && !in_set(*q, "_-#.[]=\"'^$*~>+ ,|") ) return;
        else if ((unsigned char)*q >= 0x80) return;
    List inc = {0}, exc = {0};
    int have = 0;
    if (*dom) {
        if (!domains(dom, ',', &inc, &exc)) { list_free(&inc); list_free(&exc); return; }
        have = 1;
    }
    sep();
    fputs("{\"trigger\":{\"url-filter\":\".*\"", out);
    if (have) { fputc(',', out); if (inc.n) put_list("if-domain", &inc); else put_list("unless-domain", &exc); }
    fputs("},\"action\":{\"type\":\"css-display-none\",\"selector\":", out); jstr(sel); fputs("}}", out);
    list_free(&inc); list_free(&exc);
}

static const char *maptype(const char *o)
{
    static const char *m[][2] = {{"image","image"},{"script","script"},{"stylesheet","style-sheet"},{"font","font"},
        {"media","media"},{"subdocument","document"},{"xmlhttprequest","raw"},{"websocket","raw"},{"ping","raw"},{"other","raw"}};
    for (unsigned i = 0; i < sizeof m / sizeof m[0]; i++) if (!strcmp(o, m[i][0])) return m[i][1];
    return NULL;
}
static int cmpstr(const void *a, const void *b) { return strcmp(*(char **)a, *(char **)b); }

/* trigger keys come out in the order they were first set (python dict order), the value is the last one set */
enum { K_LOAD, K_IF, K_UNLESS, K_CASE, NK };

static void convert(char *line)
{
    char *s = line; while (*s && isspace((unsigned char)*s)) s++;
    char *z = s + strlen(s); while (z > s && isspace((unsigned char)z[-1])) *--z = 0;
    line = s;
    if (!*line || *line == '!' || *line == '[' || starts(line, "@@") || strstr(line, "#@#") || strstr(line, "#?#") || strstr(line, "#$#")) return;
    char *h = strstr(line, "##");
    if (h) { cosmetic(line, h); return; }
    char *pat = line, *opts = "";
    if (strchr(line, '$') && line[0] != '/') { char *d = strchr(line, '$'); *d = 0; opts = d + 1; }
    size_t pl = strlen(pat);
    if (pl && pat[0] == '/' && pat[pl - 1] == '/') return;   /* regex rule (pl>0 below; "/" alone has len 1 and is dropped by <4) */
    if (pl < 4) return;
    for (char *q = pat; *q; q++) if (!isalnum((unsigned char)*q) || (unsigned char)*q >= 0x80) { if (!in_set(*q, "_-.*|^/:?=&%~,;") ) return; }
    char *uf = malloc(8 * pl + 64); url_filter(pat, uf);

    int order[NK], seq = 0, set[NK] = {0}; char loadv = 0;
    char *rt[64]; int nrt = 0; int ok = 1;
    List dinc = {0}, dexc = {0};
    char *copy = strdup(opts), *save = NULL;
    for (char *o = strtok_r(copy, ",", &save); o && ok; o = strtok_r(NULL, ",", &save)) {
        for (char *q = o; *q; q++) *q = tolower((unsigned char)*q);
        if (!strcmp(o, "third-party")) { loadv = 't'; if (!set[K_LOAD]) { set[K_LOAD] = 1; order[K_LOAD] = seq++; } }
        else if (!strcmp(o, "~third-party") || !strcmp(o, "first-party")) { loadv = 'f'; if (!set[K_LOAD]) { set[K_LOAD] = 1; order[K_LOAD] = seq++; } }
        else if (starts(o, "domain=")) {
            List a = {0}, b = {0};
            if (!domains(o + 7, '|', &a, &b)) { ok = 0; list_free(&a); list_free(&b); break; }
            int k = a.n ? K_IF : K_UNLESS; List *src = a.n ? &a : &b;
            if (!set[k]) { set[k] = 1; order[k] = seq++; }
            List *dst = a.n ? &dinc : &dexc; list_free(dst); *dst = *src; src->v = NULL; src->n = 0;
            list_free(&a); list_free(&b);
        }
        else if (maptype(o)) { if (nrt < 64) rt[nrt++] = (char *)maptype(o); else ok = 0; }
        else if (!strcmp(o, "match-case")) { if (!set[K_CASE]) { set[K_CASE] = 1; order[K_CASE] = seq++; } }
        else ok = 0;
    }
    free(copy);
    if (ok) {
        sep();
        fputs("{\"trigger\":{\"url-filter\":", out); jstr(uf);
        for (int i = 0; i < seq; i++) for (int k = 0; k < NK; k++) if (set[k] && order[k] == i) {
            fputc(',', out);
            if (k == K_LOAD) { fputs("\"load-type\":[", out); jstr(loadv == 't' ? "third-party" : "first-party"); fputc(']', out); }
            else if (k == K_IF) put_list("if-domain", &dinc);
            else if (k == K_UNLESS) put_list("unless-domain", &dexc);
            else if (k == K_CASE) fputs("\"url-filter-is-case-sensitive\":true", out);
        }
        if (nrt) {
            qsort(rt, nrt, sizeof *rt, cmpstr);
            fputs(",\"resource-type\":[", out);
            for (int i = 0, first = 1; i < nrt; i++) if (i == 0 || strcmp(rt[i], rt[i - 1])) { if (!first) fputc(',', out); first = 0; jstr(rt[i]); }
            fputc(']', out);
        }
        fputs("},\"action\":{\"type\":\"block\"}}", out);
    }
    list_free(&dinc); list_free(&dexc); free(uf);
}

static char *slurp(const char *path, long *n)
{
    FILE *f = fopen(path, "rb"); if (!f) { perror(path); return NULL; }
    fseek(f, 0, SEEK_END); *n = ftell(f); fseek(f, 0, SEEK_SET);
    char *b = malloc(*n + 1);
    if (!b || fread(b, 1, *n, f) != (size_t)*n) { fclose(f); free(b); fprintf(stderr, "%s: read error\n", path); return NULL; }
    fclose(f); b[*n] = 0; return b;
}

/* copy a JSON array minified (whitespace outside strings dropped, one element per line); checks the nesting */
static int merge_base(const char *path)
{
    long n; char *b = slurp(path, &n); if (!b) return 0;
    long i = 0; while (i < n && isspace((unsigned char)b[i])) i++;
    if (i >= n || b[i] != '[') { fprintf(stderr, "%s: not a JSON array\n", path); free(b); return 0; }
    int depth = 0, instr = 0, esc = 0, closed = 0; long cnt = 0; int elem = 0;
    for (; i < n; i++) {
        unsigned char c = b[i];
        if (closed) { if (!isspace(c)) { fprintf(stderr, "%s: trailing data\n", path); free(b); return 0; } continue; }
        if (instr) { fputc(c, out); if (esc) esc = 0; else if (c == '\\') esc = 1; else if (c == '"') instr = 0; continue; }
        if (isspace(c)) continue;
        if (c == '"') { instr = 1; fputc(c, out); elem = 1; continue; }
        if (c == '[' || c == '{') { if (depth == 1) elem = 1; depth++; if (depth == 1) continue; fputc(c, out); continue; }
        if (c == ']' || c == '}') { depth--; if (depth < 0) goto bad; if (depth == 0) { closed = 1; continue; } fputc(c, out); continue; }
        if (c == ',' && depth == 1) { fputs(",\n", out); cnt++; elem = 0; continue; }
        fputc(c, out);
    }
    if (!closed || instr) { bad: fprintf(stderr, "%s: broken JSON\n", path); free(b); return 0; }
    cnt += elem; free(b); nrules = cnt;
    return 1;
}

int main(int argc, char **argv)
{
    int a = 1; const char *base = NULL;
    if (argc > 2 && !strcmp(argv[1], "--merge")) { base = argv[2]; a = 3; }
    if (argc - a < 1) { fprintf(stderr, "usage: abp2webkit [--merge base.json] out.json list.txt...\n"); return 2; }
    const char *outp = argv[a++];
    out = fopen(outp, "wb"); if (!out) { perror(outp); return 1; }
    fputs("[\n", out);
    long n0 = 0;
    if (base) { if (!merge_base(base)) { fclose(out); remove(outp); return 1; } n0 = nrules; }
    for (; a < argc; a++) {
        long n; char *b = slurp(argv[a], &n); if (!b) { fclose(out); remove(outp); return 1; }
        char *p = b;   /* lines end at \n, \r\n or \r like python's universal newlines */
        while (p < b + n) {
            char *e = p; while (e < b + n && *e != '\n' && *e != '\r') e++;
            *e = 0;
            if (e > p) convert(p);
            p = e + 1;
        }
        free(b);
    }
    fputs("\n]\n", out);
    if (fclose(out)) { perror(outp); remove(outp); return 1; }
    printf("%ld base + %ld converted = %ld rules -> %s\n", n0, nrules - n0, nrules, outp);
    return 0;
}
