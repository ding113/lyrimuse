"""CTC vocabularies and the Dolphin tokenizer table (so the Swift side never needs sentencepiece)."""
import os
import sys
import unicodedata

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from aa_common import model_file  # noqa: E402

# code point ranges covered by the precomputed per-character fallback table
FALLBACK_RANGES = [
    (0x2E80, 0x2EFF),    # CJK radicals supplement
    (0x2F00, 0x2FDF),    # Kangxi radicals
    (0x3000, 0x303F),    # CJK symbols and punctuation
    (0x3040, 0x309F),    # Hiragana
    (0x30A0, 0x30FF),    # Katakana
    (0x3100, 0x312F),    # Bopomofo
    (0x3130, 0x318F),    # Hangul compatibility jamo
    (0x31F0, 0x31FF),    # Katakana phonetic extensions
    (0x3400, 0x4DBF),    # CJK extension A
    (0x4E00, 0x9FFF),    # CJK unified ideographs
    (0x1100, 0x11FF),    # Hangul jamo
    (0xAC00, 0xD7A3),    # Hangul syllables
    (0xF900, 0xFAFF),    # CJK compatibility ideographs
    (0xFF00, 0xFFEF),    # half/full-width forms
    (0x2F800, 0x2FA1F),  # CJK compatibility ideographs supplement
]


def w2v_vocab(model_id):
    import aa_models as am
    if model_id == "wav2vec2-large-960h-lv60-self":
        toks = am.w2v_large_vocab()
        return dict(vocab=toks, blank_id=toks.index("<pad>"), word_delimiter="|", word_delimiter_id=toks.index("|"))
    import torchaudio
    toks = list(torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H.get_labels())
    return dict(vocab=toks, blank_id=0, word_delimiter="|", word_delimiter_id=toks.index("|"))


def dolphin_tokenizer():
    """Returns (vocab list in units.txt order, tokenizer.json dict, coverage stats)."""
    import sentencepiece as spm
    from sentencepiece import sentencepiece_model_pb2 as pb
    import aa_models as am
    vocab = am.dolphin_symtab()
    st = {t: i for i, t in enumerate(vocab)}
    bpe = model_file("dolphin-base-ctc", "bpe.model")
    sp = spm.SentencePieceProcessor()
    sp.Load(bpe)
    mp = pb.ModelProto()
    with open(bpe, "rb") as f:
        mp.ParseFromString(f.read())
    char_fallback, stats = {}, {}
    for lo, hi in FALLBACK_RANGES:
        c = dict(direct=0, prefixed=0, fallback=0, wildcard=0)
        for cp in range(lo, hi + 1):
            ch = chr(cp)
            if unicodedata.category(ch) in ("Cn", "Cs", "Co"):
                continue
            if ch in st:
                c["direct"] += 1
                continue
            if "▁" + ch in st:
                c["prefixed"] += 1
                continue
            pieces = [p for p in sp.EncodeAsPieces(ch) if p != "▁"]   # exactly aligners.py Dolphin.unit_tokens
            ids = [st.get(p, -1) for p in pieces]
            if ids and -1 not in ids:
                char_fallback[ch] = ids
                c["fallback"] += 1
            else:
                c["wildcard"] += 1
        stats[f"U+{lo:04X}-U+{hi:04X}"] = c
    pieces = [[p.piece, round(float(p.score), 6), st[p.piece]] for p in mp.pieces if p.type == 1 and p.piece in st]
    tok = dict(
        type="sentencepiece-unigram",
        normalizer=mp.normalizer_spec.name,
        add_dummy_prefix=bool(mp.normalizer_spec.add_dummy_prefix),
        remove_extra_whitespaces=bool(mp.normalizer_spec.remove_extra_whitespaces),
        byte_fallback=bool(mp.trainer_spec.byte_fallback),
        word_boundary_piece="▁",
        char_lookup_order=["vocab[ch]", "vocab['▁' + ch]", "char_fallback[ch]", "wildcard"],
        char_fallback=char_fallback,
        char_fallback_ranges=[f"U+{lo:04X}-U+{hi:04X}" for lo, hi in FALLBACK_RANGES],
        pieces_note=("normal pieces only, as [piece, unigram log-prob score, units.txt id]; for Latin words in "
                     "mixed lines segment '▁' + NFKC(word) by maximum total score (sentencepiece unigram Viterbi). "
                     "Not used by the benchmark (it aligned CJK characters only)."),
        pieces=pieces,
    )
    return vocab, tok, stats
