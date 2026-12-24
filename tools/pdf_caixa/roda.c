#include "../../src/platform/pdf_caixa.c"
int main(int c, char **v) {
    if (c > 1) larper_pdf_caixa(v[1], v + 1);
    return 1;
}
