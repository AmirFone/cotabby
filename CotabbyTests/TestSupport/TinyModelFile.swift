import Foundation

/// A llama model of a few kilobytes with made-up weights, written as a GGUF file, so tests can run
/// the real llama.cpp path (`LlamaTokenModel`, `WordLanguageModelCore`) on a machine with no model
/// installed. What it predicts is noise, but it is the same noise every time, and it reads, rolls
/// back and branches as a real model does. Its pieces are single letters, with and without the
/// space in front, so a word is several pieces.
enum TinyModelFile {
    private static let width = 8

    static func write(to url: URL) throws {
        let pieces = vocabulary()
        var file = GGUFWriter()
        file.string("general.architecture", "llama")
        file.number("llama.context_length", 2_048)
        file.number("llama.embedding_length", UInt32(width))
        file.number("llama.block_count", 1)
        file.number("llama.feed_forward_length", UInt32(width))
        file.number("llama.attention.head_count", 2)
        file.float("llama.attention.layer_norm_rms_epsilon", 1e-5)
        file.string("tokenizer.ggml.model", "llama")
        file.strings("tokenizer.ggml.tokens", pieces.map(\.text))
        file.floats("tokenizer.ggml.scores", pieces.indices.map { -Float($0) })
        file.integers("tokenizer.ggml.token_type", pieces.map(\.type))
        file.number("tokenizer.ggml.unknown_token_id", 0)
        file.number("tokenizer.ggml.bos_token_id", 1)
        file.number("tokenizer.ggml.eos_token_id", 2)

        var generator = SeededValues()
        let square = [width, width]
        let shapes: [(String, [Int])] = [
            ("token_embd.weight", [width, pieces.count]), ("output.weight", [width, pieces.count]),
            ("output_norm.weight", [width]), ("blk.0.attn_norm.weight", [width]), ("blk.0.ffn_norm.weight", [width]),
            ("blk.0.attn_q.weight", square), ("blk.0.attn_k.weight", square), ("blk.0.attn_v.weight", square),
            ("blk.0.attn_output.weight", square), ("blk.0.ffn_gate.weight", square),
            ("blk.0.ffn_up.weight", square), ("blk.0.ffn_down.weight", square)
        ]
        for (name, shape) in shapes {
            let count = shape.reduce(1, *)
            file.tensor(name, shape: shape, values: (0..<count).map { _ in generator.next() })
        }
        try file.data().write(to: url)
    }

    /// The control pieces, the 256 bytes llama.cpp falls back to, then letters and marks.
    private static func vocabulary() -> [(text: String, type: Int32)] {
        // llama.cpp's numbers for what kind of piece each is.
        let normal: Int32 = 1
        let unknown: Int32 = 2
        let control: Int32 = 3
        let byte: Int32 = 6
        var pieces: [(String, Int32)] = [("<unk>", unknown), ("<s>", control), ("</s>", control)]
        pieces += (0...255).map { (String(format: "<0x%02X>", $0), byte) }
        let letters = "abcdefghijklmnopqrstuvwxyz"
        let marks = letters + letters.uppercased() + "'’.,!?\n"
        pieces.append(("▁", normal))
        pieces += marks.map { (String($0), normal) }
        pieces += (letters + letters.uppercased()).map { ("▁" + String($0), normal) }
        return pieces
    }

    /// Small repeatable numbers for the weights.
    private struct SeededValues {
        private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Float(state >> 40) / Float(1 << 24) - 0.5
        }
    }
}

/// The GGUF format, as far as a test model needs it: a header, key-value pairs, then the tensors'
/// descriptions and their data, each tensor starting at a multiple of 32 bytes.
private struct GGUFWriter {
    private var keys = Data()
    private var keyCount: UInt64 = 0
    private var descriptions = Data()
    private var tensorCount: UInt64 = 0
    private var weights = Data()
    private static let alignment = 32

    private static func append<Value: FixedWidthInteger>(_ value: Value, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func append(_ text: String, to data: inout Data) {
        append(UInt64(text.utf8.count), to: &data)
        data.append(contentsOf: text.utf8)
    }

    private mutating func key(_ name: String, type: UInt32) {
        Self.append(name, to: &keys)
        Self.append(type, to: &keys)
        keyCount += 1
    }

    mutating func number(_ name: String, _ value: UInt32) {
        key(name, type: 4)
        Self.append(value, to: &keys)
    }

    mutating func float(_ name: String, _ value: Float) {
        key(name, type: 6)
        Self.append(value.bitPattern, to: &keys)
    }

    mutating func string(_ name: String, _ value: String) {
        key(name, type: 8)
        Self.append(value, to: &keys)
    }

    private mutating func array(_ name: String, elementType: UInt32, count: Int) {
        key(name, type: 9)
        Self.append(elementType, to: &keys)
        Self.append(UInt64(count), to: &keys)
    }

    mutating func strings(_ name: String, _ values: [String]) {
        array(name, elementType: 8, count: values.count)
        for value in values { Self.append(value, to: &keys) }
    }

    mutating func floats(_ name: String, _ values: [Float]) {
        array(name, elementType: 6, count: values.count)
        for value in values { Self.append(value.bitPattern, to: &keys) }
    }

    mutating func integers(_ name: String, _ values: [Int32]) {
        array(name, elementType: 5, count: values.count)
        for value in values { Self.append(value, to: &keys) }
    }

    /// `shape` with the fastest-moving dimension first, as ggml counts.
    mutating func tensor(_ name: String, shape: [Int], values: [Float]) {
        Self.append(name, to: &descriptions)
        Self.append(UInt32(shape.count), to: &descriptions)
        for dimension in shape { Self.append(UInt64(dimension), to: &descriptions) }
        Self.append(UInt32(0), to: &descriptions)
        Self.append(UInt64(weights.count), to: &descriptions)
        for value in values { Self.append(value.bitPattern, to: &weights) }
        Self.pad(&weights)
        tensorCount += 1
    }

    private static func pad(_ data: inout Data) {
        let past = data.count % alignment
        if past != 0 { data.append(Data(count: alignment - past)) }
    }

    func data() -> Data {
        var file = Data("GGUF".utf8)
        Self.append(UInt32(3), to: &file)
        Self.append(tensorCount, to: &file)
        Self.append(keyCount, to: &file)
        file.append(keys)
        file.append(descriptions)
        Self.pad(&file)
        file.append(weights)
        return file
    }
}
