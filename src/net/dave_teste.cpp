// Só nos testes (net/dave_video_teste.zig): o encryptor e o decryptor do libdave com uma
// chave fixa, sem grupo MLS, para conferir que um quadro de vídeo da nossa câmera vai e
// volta pelo DAVE com as partes em claro do codec certo (os códigos de início e os
// cabeçalhos dos NALs do H.264, o começo do VP8) e que o empacotador e o montador no
// meio do caminho não estragam a autenticação.
#include <cstring>
#include <memory>
#include <vector>

#include <bytes/bytes.h>
#include <dave/logger.h>

#include "decryptor.h"
#include "encryptor.h"

namespace {

using namespace discord::dave;

class ChaveFixa final : public IKeyRatchet {
public:
    EncryptionKey GetKey(KeyGeneration geracao) noexcept override
    {
        std::vector<uint8_t> k(16, 0);
        for (size_t i = 0; i < 16; i++) {
            k[i] = static_cast<uint8_t>(i * 7 + 3 + geracao);
        }
        return EncryptionKey(k);
    }
    void DeleteKey(KeyGeneration) noexcept override {}
    std::vector<uint8_t> GetDomainIdentity() const noexcept override { return {}; }
};

// Sem o log do libdave: cada quadro escreve linhas no stderr, e o executor dos testes só
// lê o stderr no fim (o cano enche e o teste para).
void semLog(LoggingSeverity, const char*, int, const std::string&) {}

struct Par {
    Encryptor enc;
    Decryptor dec;
};

} // namespace

extern "C" {

// Um par encryptor/decryptor com a mesma chave; `codec` como os DAVE_CODEC_* do dave.h.
void* larper_dave_teste_abre(uint32_t ssrc, int codec)
{
    SetLogSink(semLog);
    auto* p = new Par();
    p->enc.SetKeyRatchet(std::make_unique<ChaveFixa>());
    p->enc.AssignSsrcToCodec(ssrc, static_cast<Codec>(codec));
    p->dec.TransitionToKeyRatchet(std::make_unique<ChaveFixa>());
    return p;
}

void larper_dave_teste_fecha(void* par)
{
    delete static_cast<Par*>(par);
}

// 0 = cifrou; `escrito` diz quanto.
int larper_dave_teste_cifra(void* par, uint32_t ssrc, const uint8_t* q, size_t n, uint8_t* out, size_t cap, size_t* escrito)
{
    auto* p = static_cast<Par*>(par);
    return static_cast<int>(p->enc.Encrypt(MediaType::Video, ssrc, ArrayView<const uint8_t>(q, n), ArrayView<uint8_t>(out, cap), escrito));
}

int larper_dave_teste_decifra(void* par, const uint8_t* q, size_t n, uint8_t* out, size_t cap, size_t* escrito)
{
    auto* p = static_cast<Par*>(par);
    return static_cast<int>(p->dec.Decrypt(MediaType::Video, ArrayView<const uint8_t>(q, n), ArrayView<uint8_t>(out, cap), escrito));
}

size_t larper_dave_teste_max(void* par, size_t n)
{
    auto* p = static_cast<Par*>(par);
    return p->enc.GetMaxCiphertextByteSize(MediaType::Video, n);
}

} // extern "C"
