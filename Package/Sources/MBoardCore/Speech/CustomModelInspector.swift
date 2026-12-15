import Foundation

public enum BuiltInModelMatch: Equatable, Sendable {
    case builtInSpeech(SpeechEngineKind)
    case builtInTranslator
}

public enum ModelCompatibilityStatus: Equatable, Sendable {
    case compatible(format: CustomModelFormat, role: CustomModelRole, subdir: String?)
    case unsupported(reason: String)
}

public struct HFInspectionResult: Equatable, Sendable {
    public let repoID: String
    public let revision: String
    public let suggestedName: String
    public let author: String?
    public let license: String?
    public let estimatedBytes: UInt64
    public let builtInMatch: BuiltInModelMatch?
    public let compatibility: ModelCompatibilityStatus

    public init(
        repoID: String,
        revision: String,
        suggestedName: String,
        author: String?,
        license: String?,
        estimatedBytes: UInt64,
        builtInMatch: BuiltInModelMatch?,
        compatibility: ModelCompatibilityStatus
    ) {
        self.repoID = repoID
        self.revision = revision
        self.suggestedName = suggestedName
        self.author = author
        self.license = license
        self.estimatedBytes = estimatedBytes
        self.builtInMatch = builtInMatch
        self.compatibility = compatibility
    }
}

public struct LocalFolderInspectionResult: Equatable, Sendable {
    public let folderURL: URL
    public let suggestedName: String
    public let sizeBytes: UInt64
    public let compatibility: ModelCompatibilityStatus

    public init(
        folderURL: URL,
        suggestedName: String,
        sizeBytes: UInt64,
        compatibility: ModelCompatibilityStatus
    ) {
        self.folderURL = folderURL
        self.suggestedName = suggestedName
        self.sizeBytes = sizeBytes
        self.compatibility = compatibility
    }
}

public enum CustomModelInspectorError: LocalizedError, Equatable, Sendable {
    case invalidHuggingFaceInput
    case networkFailure(String)
    case repoNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHuggingFaceInput:
            return "Enter a valid HuggingFace repository ID (e.g. freococo/MyanmarTranslator-210M-Pro) or URL."
        case .networkFailure(let detail):
            return "Could not inspect HuggingFace repo: \(detail)"
        case .repoNotFound(let repo):
            return "HuggingFace repository not found or private: \(repo)"
        }
    }
}

private struct HFModelMetadataDTO: Decodable {
    struct ConfigDTO: Decodable {
        let architectures: [String]?
        let model_type: String?
    }
    struct CardDataDTO: Decodable {
        let license: LicenseField?
        enum LicenseField: Decodable {
            case single(String)
            case list([String])
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let s = try? c.decode(String.self) {
                    self = .single(s)
                } else if let arr = try? c.decode([String].self) {
                    self = .list(arr)
                } else {
                    self = .single("")
                }
            }
            var summary: String? {
                switch self {
                case .single(let s): return s.isEmpty ? nil : s
                case .list(let arr): return arr.isEmpty ? nil : arr.joined(separator: ", ")
                }
            }
        }
    }

    let id: String?
    let modelId: String?
    let author: String?
    let sha: String?
    let pipeline_tag: String?
    let tags: [String]?
    let config: ConfigDTO?
    let cardData: CardDataDTO?
}

private struct HFTreeItemDTO: Decodable {
    let type: String
    let path: String
    let size: UInt64?
}

private struct HFConfigProbeDTO: Decodable {
    let architectures: [String]?
    let model_type: String?
}

public enum CustomModelInspector {
    public static func parseHuggingFaceRepoID(_ rawInput: String) -> String? {
        var text = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let qIdx = text.firstIndex(of: "?") {
            text = String(text[..<qIdx])
        }
        if let hIdx = text.firstIndex(of: "#") {
            text = String(text[..<hIdx])
        }

        if text.lowercased().hasPrefix("https://") || text.lowercased().hasPrefix("http://") {
            guard let url = URL(string: text),
                  let host = url.host?.lowercased(),
                  host == "huggingface.co" || host == "www.huggingface.co" || host == "hf.co"
            else {
                return nil
            }
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            guard parts.count >= 2 else { return nil }
            let owner = parts[0]
            let repo = parts[1]
            let reserved = Set(["datasets", "spaces", "docs", "models", "settings", "login", "join"])
            guard !reserved.contains(owner.lowercased()) else { return nil }
            text = "\(owner)/\(repo)"
        } else if text.lowercased().hasPrefix("huggingface.co/") || text.lowercased().hasPrefix("hf.co/") {
            let stripped = text.split(separator: "/", omittingEmptySubsequences: true)
            guard stripped.count >= 3 else { return nil }
            text = "\(stripped[1])/\(stripped[2])"
        }

        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        let validPart = #"^[A-Za-z0-9._-]+$"#
        guard parts[0].range(of: validPart, options: .regularExpression) != nil,
              parts[1].range(of: validPart, options: .regularExpression) != nil,
              parts[0] != ".", parts[0] != "..",
              parts[1] != ".", parts[1] != ".."
        else {
            return nil
        }
        return "\(parts[0])/\(parts[1])"
    }

    public static func matchBuiltInRepo(_ repoID: String) -> BuiltInModelMatch? {
        switch repoID.lowercased() {
        case "freococo/myanmartranslator-210m-pro":
            return .builtInTranslator
        case "yeenyunn/nara-sar":
            return .builtInSpeech(.naraSAR)
        case "aungzaythant/raj-0.6b":
            return .builtInSpeech(.rajLocalMLX)
        case "thura2/freococo-myanmar-asr-onnx":
            return .builtInSpeech(.freococoBurmeseOnly)
        default:
            return nil
        }
    }

    public static func inspectHuggingFaceRepo(
        _ rawInput: String,
        session: URLSession = .shared
    ) async throws -> HFInspectionResult {
        guard let repoID = parseHuggingFaceRepoID(rawInput) else {
            throw CustomModelInspectorError.invalidHuggingFaceInput
        }

        let metaURL = URL(string: "https://huggingface.co/api/models/\(repoID)")!
        let metaData = try await fetchData(url: metaURL, repoID: repoID, session: session)
        let meta = try JSONDecoder().decode(HFModelMetadataDTO.self, from: metaData)
        let revision = (meta.sha?.isEmpty == false) ? meta.sha! : "main"

        let treeURL = URL(string: "https://huggingface.co/api/models/\(repoID)/tree/\(revision)?recursive=1")!
        let treeData = try await fetchData(url: treeURL, repoID: repoID, session: session)
        let treeItems = try JSONDecoder().decode([HFTreeItemDTO].self, from: treeData)

        let files = treeItems.filter { item in
            item.type == "file"
                && !item.path.hasPrefix("checkpoint-")
                && !item.path.contains("/checkpoint-")
                && !item.path.hasSuffix(".pt")
        }

        var configHint = meta.config.map { HFConfigProbeDTO(architectures: $0.architectures, model_type: $0.model_type) }
        let filePaths = Set(files.map(\.path))

        // Probe mlx/config.json if no top-level config hint or if mlx/ subdir exists
        let configProbePath: String? = {
            if filePaths.contains("config.json") && configHint == nil {
                return "config.json"
            }
            if !filePaths.contains("model.safetensors"), filePaths.contains("mlx/config.json") {
                return "mlx/config.json"
            }
            return nil
        }()
        if let probePath = configProbePath,
           let probeURL = URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(probePath)"),
           let probeData = try? await fetchData(url: probeURL, repoID: repoID, session: session),
           let decoded = try? JSONDecoder().decode(HFConfigProbeDTO.self, from: probeData) {
            configHint = decoded
        }

        let compatibility = detectCompatibility(
            filePaths: files.map(\.path),
            modelType: configHint?.model_type,
            architectures: configHint?.architectures ?? [],
            tags: meta.tags ?? [],
            pipelineTag: meta.pipeline_tag
        )

        let estimatedBytes = estimateBytes(files: files, compatibility: compatibility)
        let license = meta.cardData?.license?.summary ?? meta.tags?.first(where: { $0.hasPrefix("license:") }).map {
            String($0.dropFirst("license:".count))
        }
        let suggestedName = repoID.split(separator: "/").last.map(String.init) ?? repoID

        return HFInspectionResult(
            repoID: repoID,
            revision: revision,
            suggestedName: suggestedName,
            author: meta.author,
            license: license,
            estimatedBytes: estimatedBytes,
            builtInMatch: matchBuiltInRepo(repoID),
            compatibility: compatibility
        )
    }

    public static func inspectLocalDirectory(_ folderURL: URL) -> LocalFolderInspectionResult {
        let fm = FileManager.default
        let resolved = folderURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else {
            return LocalFolderInspectionResult(
                folderURL: resolved,
                suggestedName: resolved.lastPathComponent,
                sizeBytes: 0,
                compatibility: .unsupported(reason: "Selected path is not a directory.")
            )
        }

        var relFiles: [String] = []
        if let enumerator = fm.enumerator(
            at: resolved,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let basePath = resolved.path.hasSuffix("/") ? resolved.path : resolved.path + "/"
            for case let fileURL as URL in enumerator {
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let full = fileURL.standardizedFileURL.path
                if full.hasPrefix(basePath) {
                    relFiles.append(String(full.dropFirst(basePath.count)))
                }
            }
        }

        var configHint: HFConfigProbeDTO?
        for candidate in ["config.json", "mlx/config.json"] {
            let cfgURL = resolved.appendingPathComponent(candidate)
            if let data = try? Data(contentsOf: cfgURL),
               let decoded = try? JSONDecoder().decode(HFConfigProbeDTO.self, from: data) {
                configHint = decoded
                break
            }
        }

        let compatibility = detectCompatibility(
            filePaths: relFiles,
            modelType: configHint?.model_type,
            architectures: configHint?.architectures ?? [],
            tags: [],
            pipelineTag: nil
        )
        let size = MBoardPaths.directorySizeBytes(at: resolved)

        return LocalFolderInspectionResult(
            folderURL: resolved,
            suggestedName: resolved.lastPathComponent,
            sizeBytes: size,
            compatibility: compatibility
        )
    }

    static func detectCompatibility(
        filePaths: [String],
        modelType: String?,
        architectures: [String],
        tags: [String],
        pipelineTag: String?
    ) -> ModelCompatibilityStatus {
        let pathSet = Set(filePaths)
        let normalizedType = modelType?.lowercased() ?? ""
        let archSet = Set(architectures.map { $0.lowercased() })

        // 1. Nara SAR (ONNX + KenLM)
        if pathSet.contains("sar.json") && pathSet.contains("language.lm") && pathSet.contains("onnx/acoustic.onnx") {
            return .compatible(format: .naraSAR, role: .speech, subdir: nil)
        }

        // 2. MyanmarTranslator (MLX)
        let isTranslatorConfig = normalizedType == "myanmartranslator"
            || archSet.contains("myanmartranslatorforconditionalgeneration")
        if isTranslatorConfig && pathSet.contains("model.safetensors") && pathSet.contains("tokenizer.model") {
            return .compatible(format: .myanmarTranslatorMLX, role: .translation, subdir: nil)
        }

        // 3. Qwen3-ASR (MLX) — root or mlx/ subdir
        let rootSafetensors = filePaths.contains { !$0.contains("/") && $0.hasSuffix(".safetensors") }
        let mlxSafetensors = filePaths.contains { $0.hasPrefix("mlx/") && $0.hasSuffix(".safetensors") }
        let looksLikeQwenASR = normalizedType.contains("qwen3_asr")
            || normalizedType.contains("qwen")
            || archSet.contains(where: { $0.contains("qwen3asr") || $0.contains("qwen3") })
            || tags.contains(where: { $0.lowercased().contains("mlx") || $0.lowercased().contains("qwen3-asr") })
            || pipelineTag == "automatic-speech-recognition"

        if mlxSafetensors && !rootSafetensors && (pathSet.contains("mlx/config.json") || looksLikeQwenASR) {
            if pathSet.contains("mlx/vocab.json") || pathSet.contains("mlx/tokenizer.json") {
                return .compatible(format: .mlxQwen3ASR, role: .speech, subdir: "mlx")
            }
        }
        if rootSafetensors && looksLikeQwenASR && (pathSet.contains("vocab.json") || pathSet.contains("tokenizer.json")) {
            return .compatible(format: .mlxQwen3ASR, role: .speech, subdir: nil)
        }

        // 4. CTC ONNX (freococo-compatible)
        if let firstONNX = filePaths.sorted().first(where: { $0.hasSuffix(".onnx") }) {
            let subdir = firstONNX.contains("/") ? String(firstONNX.split(separator: "/").dropLast().joined(separator: "/")) : nil
            return .compatible(format: .ctcONNX, role: .speech, subdir: subdir)
        }

        if pathSet.contains(where: { $0.hasSuffix(".bin") || $0.hasSuffix(".pt") }) && !rootSafetensors && !mlxSafetensors {
            return .unsupported(reason: "This repository only provides PyTorch (.bin/.pt) weights. MBoard requires MLX (.safetensors) or ONNX weights to run natively on macOS without PyTorch.")
        }

        return .unsupported(reason: "Unsupported model layout. Supported local formats: MyanmarTranslator (MLX), Qwen3-ASR (MLX), Nara SAR (ONNX), or Burmese CTC (ONNX).")
    }

    private static func estimateBytes(files: [HFTreeItemDTO], compatibility: ModelCompatibilityStatus) -> UInt64 {
        guard case .compatible(let format, _, let subdir) = compatibility else {
            return 0
        }
        let prefix = subdir.map { $0.hasSuffix("/") ? $0 : $0 + "/" } ?? ""
        var total: UInt64 = 0
        for item in files {
            let rel: String
            if !prefix.isEmpty {
                guard item.path.hasPrefix(prefix) else { continue }
                rel = String(item.path.dropFirst(prefix.count))
            } else {
                rel = item.path
            }
            let base = URL(fileURLWithPath: rel).lastPathComponent
            if base.hasPrefix("training_") || base == "README.md" || base == ".gitattributes" {
                continue
            }
            switch format {
            case .myanmarTranslatorMLX:
                let allowed: Set<String> = [
                    "model.safetensors", "tokenizer.model", "config.json",
                    "generation_config.json", "tokenizer_config.json", "special_tokens_map.json",
                    "LICENSE", "NOTICE",
                ]
                if allowed.contains(rel) { total += item.size ?? 0 }
            case .mlxQwen3ASR:
                if rel.hasSuffix(".safetensors") || rel.hasSuffix(".json") || base == "merges.txt" || base == "tokenizer.model" || base.hasPrefix("LICENSE") || base.hasPrefix("NOTICE") {
                    total += item.size ?? 0
                }
            case .ctcONNX:
                if rel.hasSuffix(".onnx") || rel.hasSuffix(".json") || base.hasPrefix("LICENSE") || base.hasPrefix("NOTICE") {
                    total += item.size ?? 0
                }
            case .naraSAR:
                total += item.size ?? 0
            case .openRouterCloud:
                break
            }
        }
        return total
    }

    private static func fetchData(url: URL, repoID: String, session: URLSession) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw CustomModelInspectorError.networkFailure(error.localizedDescription)
        }
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 || http.statusCode == 401 || http.statusCode == 403 {
                throw CustomModelInspectorError.repoNotFound(repoID)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw CustomModelInspectorError.networkFailure("HTTP \(http.statusCode)")
            }
        }
        return data
    }
}
