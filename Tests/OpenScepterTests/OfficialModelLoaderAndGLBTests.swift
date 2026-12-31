import Foundation
import JavaScriptCore
import Testing
@testable import OpenScepter
@testable import OpenScepterCore

@Suite("Embedded WhisPrompt GLB and production stage parser")
struct OfficialModelLoaderAndGLBTests {
    private typealias Loader = OfficialModelAssetLoader
    private typealias JSON = [String: Any]

    /// Three vertices per accessor, with distinct, four-byte-aligned buffer views.
    private struct Fixture {
        var binary = Data()
        var views: [JSON] = []
        var accessors: [JSON] = []

        mutating func add<T>(_ values: [T], _ component: Int, type: String = "VEC3",
                             normalized: Bool = false, stride: Int = 0, offset: Int = 0) -> Int {
            let start = binary.count
            values.withUnsafeBytes { binary.append(contentsOf: $0) }
            var view: JSON = ["buffer": 0, "byteOffset": start, "byteLength": binary.count - start]
            if stride > 0 { view["byteStride"] = stride }
            views.append(view)
            while binary.count % 4 != 0 { binary.append(0) }
            accessors.append(["bufferView": views.count - 1, "count": 3, "type": type,
                              "componentType": component, "byteOffset": offset, "normalized": normalized])
            return accessors.count - 1
        }

        func glb(nodes: [JSON], meshes: [[JSON]], sceneRoots: [Int]? = nil) throws -> Data {
            var gltf: JSON = [
                "asset": ["version": "2.0"], "buffers": [["byteLength": binary.count]],
                "bufferViews": views, "accessors": accessors, "nodes": nodes,
                "meshes": meshes.map { ["primitives": $0] }
            ]
            if accessors.contains(where: { ($0["type"] as? String) == "VEC3" && ($0["componentType"] as? Int) != 5126 }) {
                gltf["extensionsUsed"] = ["KHR_mesh_quantization"]
            }
            if let sceneRoots {
                gltf["scene"] = 1
                gltf["scenes"] = [["nodes": [nodes.count - 1]], ["nodes": sceneRoots]]
            }
            var json = try JSONSerialization.data(withJSONObject: gltf, options: [.sortedKeys])
            while json.count % 4 != 0 { json.append(0x20) }
            var data = Data(Loader.gltfMagic)
            func put(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { data.append(contentsOf: $0) } }
            put(2)
            put(28 + json.count + binary.count)
            put(json.count)
            put(0x4E4F534A)
            data.append(json)
            put(binary.count)
            put(0x004E4942)
            data.append(binary)
            return data
        }
    }

    private func legacy(_ name: String) throws -> Data {
        var fixture = Fixture()
        let pos = fixture.add([0,0,0, 1,0,0, 0,1,0] as [Float], 5126)
        let normal = fixture.add([0,0,1, 0,0,1, 0,0,1] as [Float], 5126)
        let indices = fixture.add([0,1,2] as [UInt32], 5125, type: "SCALAR")
        return try fixture.glb(nodes: [["mesh": 0, "name": name, "translation": [-1,2,0], "scale": [2,2,2]]],
                               meshes: [[["attributes": ["POSITION": pos, "NORMAL": normal], "indices": indices]]])
    }

    @Test func markerPriorityAndRepeatedOccurrences() throws {
        let old = try legacy("外壳")
        let new = try legacy("触控版")
        let oldPath = Data("/models/wp-handheld-device-1.0.glb".utf8)
        let newPath = Data("/bindings/whisprompt-device.glb".utf8)
        let oldPayload = oldPath + (try #require(Loader.encodeBrotli(old)))
        let newPayload = newPath + (try #require(Loader.encodeBrotli(new)))
        let dummy = Data("const path = '/bindings/whisprompt-device.glb';".utf8)
        let container = dummy + newPayload + Data([1,2,3])
        #expect(Loader.extractGLBFromEmbeddedContainer(oldPayload) == old)
        #expect(Loader.extractGLBFromEmbeddedContainer(newPayload) == new)
        #expect(Loader.extractGLBFromEmbeddedContainer(container) == new)
        #expect(Loader.extractGLBFromEmbeddedContainer(container + oldPayload) == old)
        #expect(Loader.extractGLBFromEmbeddedContainer(container + oldPayload, markers: Loader.assetMarkerPaths.reversed()) == new)
        #expect(Loader.extractGLBFromEmbeddedContainer(dummy) == nil)
        #expect(Loader.extractGLBFromEmbeddedContainer(newPayload, marker: "") == nil)
        let invalid = try #require(Loader.encodeBrotli(Data("not a model".utf8)))
        #expect(Loader.extractGLBFromEmbeddedContainer(newPath + invalid + newPayload) == new)
    }

    private func parse(_ data: Data) throws -> JSContext {
        let js = try #require(JSContext())
        js.exceptionHandler = { _, error in Issue.record("Stage JS failed: \(error?.toString() ?? "unknown")") }
        js.evaluateScript(ScepterWebGL2StageTemplate.glbParserScript)
        let buffer = try #require(js.evaluateScript("const bytes = new ArrayBuffer(\(data.count)); bytes"))
        let ptr = try #require(JSObjectGetArrayBufferBytesPtr(js.jsGlobalContextRef, buffer.jsValueRef, nil))
        data.copyBytes(to: ptr.assumingMemoryBound(to: UInt8.self), count: data.count)
        js.evaluateScript("""
            const parts = parseGLB(bytes);
            const part = name => parts.find(p => p.name === name);
            const close = (actual, expected, eps = 1e-6) => actual.length === expected.length &&
              expected.every((x, i) => Math.abs(actual[i] - x) < eps);
            """)
        #expect(js.evaluateScript("""
            parts.every(p => p.positions instanceof Float32Array && p.normals instanceof Float32Array &&
              p.indices instanceof Uint32Array && p.positions.length === p.normals.length &&
              p.positions.length > 0 && p.positions.every(Number.isFinite) && p.normals.every(Number.isFinite) &&
              p.indices.every(i => i < p.positions.length / 3))
            """).toBool())
        return js
    }

    @Test func installedModelHasUsableControls() throws {
        let path = Loader.defaultOfficialBinaryPath
        guard FileManager.default.isReadableFile(atPath: path) else { return }
        let glb = try #require(Loader().loadDeviceGLB(fromBinaryAt: path))
        let js = try parse(glb)
        #expect(js.evaluateScript("parts.length >= 8 && ['外壳','触控版','按键1','按键2','按键3','金属滑轮'].every(part)").toBool())
    }

    @Test func legacyFloatSceneAndStageScript() throws {
        let html = ScepterWebGL2StageTemplate.html
        #expect(html.contains(ScepterWebGL2StageTemplate.glbParserScript))
        let js = try parse(legacy("外壳"))
        #expect(js.evaluateScript("parts.length === 1 && close(part('外壳').positions, [-1,2,0, 1,2,0, -1,4,0])").toBool())
        #expect(js.evaluateScript("close(parts[0].normals, [0,0,1, 0,0,1, 0,0,1]) && close(parts[0].indices, [0,1,2])").toBool())
        let script = try #require(html.components(separatedBy: "<script>").last?.components(separatedBy: "</script>").first)
        js.setObject(script, forKeyedSubscript: "stageSource" as NSString)
        #expect(js.evaluateScript("typeof new Function(stageSource) === 'function'").toBool())
    }

    @Test func hierarchicalQuantizationAndSemanticMerging() throws {
        var fixture = Fixture()
        let indices = fixture.add([0,1,2] as [UInt8], 5121, type: "SCALAR")
        let pos = fixture.add([99,0,0,0, 99,3,0,0, 99,0,5,0] as [UInt16], 5123, stride: 8, offset: 2)
        let normal = fixture.add([32767,32767,0, -32768,0,0, 0,0,32767] as [Int16], 5122, normalized: true)
        let prim: JSON = ["attributes": ["POSITION": pos, "NORMAL": normal], "indices": indices]
        let angle = Double.pi / 4
        let nodes: [JSON] = [
            ["name": "外壳", "translation": [10,20,30], "rotation": [0,0,sin(angle),cos(angle)], "children": [1,3,6,8]],
            ["matrix": [1,0,0,0, 0,1,0,0, 0,0,1,0, 1,2,3,1], "children": [2]],
            ["name": "quantized", "mesh": 0, "scale": [0.5,0.25,1], "translation": [2,0,0]],
            ["name": "触控版", "children": [4,5]],
            ["name": "leaf", "mesh": 1],
            ["mesh": 0, "translation": [0,5,0]],
            ["name": "按键1", "children": [7]],
            ["name": "leaf", "mesh": 0, "scale": [1e-6,2e-6,1e-6]],
            ["name": "按键内腔", "children": [9]],
            ["mesh": 0, "scale": [-1,1,1]],
            ["mesh": 0, "name": "unused scene"]
        ]
        let data = try fixture.glb(nodes: nodes, meshes: [[prim], [prim, prim]], sceneRoots: [0])
        let js = try parse(data)
        #expect(js.evaluateScript("parts.map(p => p.name).join(',') === '外壳,触控版,按键1,按键内腔'").toBool())
        #expect(js.evaluateScript("close(part('外壳').positions, [8,23,33, 8,24.5,33, 6.75,23,33])").toBool())
        #expect(js.evaluateScript("close(part('外壳').normals, [-2/Math.sqrt(5),1/Math.sqrt(5),0, 0,-1,0, 0,0,1])").toBool())
        #expect(js.evaluateScript("close(part('触控版').indices, [0,1,2,3,4,5,6,7,8]) && part('触控版').positions[18] === 5").toBool())
        #expect(js.evaluateScript("close(part('按键1').normals.slice(0,3), [-1/Math.sqrt(5),2/Math.sqrt(5),0])").toBool())
        #expect(js.evaluateScript("close(part('按键内腔').indices, [0,2,1]) && close(part('按键内腔').normals.slice(3,6), [0,1,0])").toBool())
    }

    @Test func normalizedIntegersAndGeneratedNormals() throws {
        var fixture = Fixture()
        let signed = fixture.add([-128,0,0, 127,0,0, 0,64,0] as [Int8], 5120, normalized: true)
        let unsigned = fixture.add([0,0,0, 255,0,0, 0,128,0] as [UInt8], 5121, normalized: true)
        let shorts = fixture.add([0,0,0, 65535,0,0, 0,32768,0] as [UInt16], 5123, normalized: true)
        let signedShorts = fixture.add([-32768,0,0, 32767,0,0, 0,16384,0] as [Int16], 5122, normalized: true)
        let indices = fixture.add([0,1,2] as [UInt16], 5123, type: "SCALAR")
        let nodes: [JSON] = [
            ["name": "A", "mesh": 0, "scale": [-1,1,1]],
            ["name": "B", "mesh": 1, "rotation": [1,0,0,1]],
            ["name": "C", "mesh": 2], ["name": "D", "mesh": 3]
        ]
        let data = try fixture.glb(nodes: nodes, meshes: [
            [["attributes": ["POSITION": signed]]],
            [["attributes": ["POSITION": unsigned], "indices": indices]],
            [["attributes": ["POSITION": shorts]]],
            [["attributes": ["POSITION": signedShorts]]]
        ])
        let js = try parse(data)
        #expect(js.evaluateScript("close(part('A').positions, [1,0,0, -1,0,0, 0,64/127,0]) && close(part('A').indices, [0,2,1])").toBool())
        #expect(js.evaluateScript("close(part('A').normals, [0,0,1, 0,0,1, 0,0,1])").toBool())
        #expect(js.evaluateScript("close(part('B').positions, [0,0,0, 1,0,0, 0,0,128/255])").toBool())
        #expect(js.evaluateScript("close(part('B').normals, [0,-1,0, 0,-1,0, 0,-1,0])").toBool())
        #expect(js.evaluateScript("close(part('C').positions, [0,0,0, 1,0,0, 0,32768/65535,0])").toBool())
        #expect(js.evaluateScript("close(part('D').positions, [-1,0,0, 1,0,0, 0,16384/32767,0])").toBool())
    }
}
