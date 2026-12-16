#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct RGB {
    var r: Double
    var g: Double
    var b: Double
}

func clamp(_ value: Double, min minVal: Double, max maxVal: Double) -> Double {
    Swift.max(minVal, Swift.min(maxVal, value))
}

func dist2(_ a: RGB, _ b: RGB) -> Double {
    let dr = a.r - b.r
    let dg = a.g - b.g
    let db = a.b - b.b
    return dr * dr + dg * dg + db * db
}

func savePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "GenerateIcons", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination at \(url.path)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "GenerateIcons", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG at \(url.path)"])
    }
}

func renderScaledIcon(from source: CGImage, canvasSize: Int, bodySize: Int, colorSpace: CGColorSpace) throws -> CGImage {
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: canvasSize,
        height: canvasSize,
        bitsPerComponent: 8,
        bytesPerRow: canvasSize * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw NSError(domain: "GenerateIcons", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate CGContext \(canvasSize)x\(canvasSize)"])
    }
    ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
    ctx.interpolationQuality = .high
    let origin = Double(canvasSize - bodySize) / 2.0
    ctx.draw(source, in: CGRect(x: origin, y: origin, width: Double(bodySize), height: Double(bodySize)))
    guard let outImage = ctx.makeImage() else {
        throw NSError(domain: "GenerateIcons", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to make scaled CGImage"])
    }
    return outImage
}

func writeICO(pngEntries: [(size: Int, data: Data)], to url: URL) throws {
    var ico = Data()
    // ICONDIR: reserved (2B = 0), type (2B = 1 for ICO), count (2B)
    let count = UInt16(pngEntries.count)
    ico.append(contentsOf: [0, 0, 1, 0])
    ico.append(UInt8(count & 0xFF))
    ico.append(UInt8((count >> 8) & 0xFF))

    var offset = 6 + 16 * pngEntries.count
    for entry in pngEntries {
        let dimByte = UInt8(entry.size >= 256 ? 0 : entry.size)
        ico.append(dimByte) // width
        ico.append(dimByte) // height
        ico.append(0) // color palette count
        ico.append(0) // reserved
        // planes = 1 (LE)
        ico.append(contentsOf: [1, 0])
        // bpp = 32 (LE)
        ico.append(contentsOf: [32, 0])
        // byte size (UInt32 LE)
        let size32 = UInt32(entry.data.count)
        ico.append(UInt8(size32 & 0xFF))
        ico.append(UInt8((size32 >> 8) & 0xFF))
        ico.append(UInt8((size32 >> 16) & 0xFF))
        ico.append(UInt8((size32 >> 24) & 0xFF))
        // offset (UInt32 LE)
        let off32 = UInt32(offset)
        ico.append(UInt8(off32 & 0xFF))
        ico.append(UInt8((off32 >> 8) & 0xFF))
        ico.append(UInt8((off32 >> 16) & 0xFF))
        ico.append(UInt8((off32 >> 24) & 0xFF))
        offset += entry.data.count
    }

    for entry in pngEntries {
        ico.append(entry.data)
    }
    try ico.write(to: url)
}

// Resolve repository root from script path
let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let resourcesDir = repoRoot.appendingPathComponent("Resources", isDirectory: true)
let assetsDir = resourcesDir.appendingPathComponent("Assets", isDirectory: true)
let inputURL = assetsDir.appendingPathComponent("veyo-logo-original.webp")

guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
    fatalError("Could not create sRGB color space")
}

guard let imgSource = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
      let sourceCGImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil) else {
    fatalError("Could not load \(inputURL.path)")
}

let width = sourceCGImage.width
let height = sourceCGImage.height
var pixels = [UInt8](repeating: 0, count: width * height * 4)

guard let readCtx = CGContext(
    data: &pixels,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: width * 4,
    space: srgb,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create source bitmap context")
}
readCtx.draw(sourceCGImage, in: CGRect(x: 0, y: 0, width: width, height: height))

func getRGB(_ x: Int, _ y: Int) -> RGB {
    let i = (y * width + x) * 4
    return RGB(r: Double(pixels[i]), g: Double(pixels[i + 1]), b: Double(pixels[i + 2]))
}

// Step A: Sample 4 corners for outer background B, and dark-teal rounded square F
let corners = [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)]
var sumB = RGB(r: 0, g: 0, b: 0)
for (cx, cy) in corners {
    let c = getRGB(cx, cy)
    sumB.r += c.r
    sumB.g += c.g
    sumB.b += c.b
}
let B = RGB(r: sumB.r / 4.0, g: sumB.g / 4.0, b: sumB.b / 4.0)
let F = RGB(r: 12.0, g: 48.0, b: 47.0)

// BFS flood-fill from all 4 image corners across exterior light pixels
var exterior = [Bool](repeating: false, count: width * height)
var queue = [(Int, Int)]()
queue.reserveCapacity(width * height / 2)

for (cx, cy) in corners {
    let idx = cy * width + cx
    if !exterior[idx] {
        exterior[idx] = true
        queue.append((cx, cy))
    }
}

var qHead = 0
let dirs = [(-1, 0), (1, 0), (0, -1), (0, 1)]
while qHead < queue.count {
    let (x, y) = queue[qHead]
    qHead += 1
    for (dx, dy) in dirs {
        let nx = x + dx
        let ny = y + dy
        if nx < 0 || nx >= width || ny < 0 || ny >= height { continue }
        let nIdx = ny * width + nx
        if exterior[nIdx] { continue }
        let c = getRGB(nx, ny)
        let minChannel = Swift.min(c.r, Swift.min(c.g, c.b))
        if dist2(c, B) < dist2(c, F) || minChannel > 130.0 {
            exterior[nIdx] = true
            queue.append((nx, ny))
        }
    }
}

// Dilate exterior mask by 3 pixels inward to form edgeZone
var affected = exterior
for y in 0..<height {
    for x in 0..<width {
        let idx = y * width + x
        if !exterior[idx] { continue }
        for dy in -3...3 {
            let ny = y + dy
            if ny < 0 || ny >= height { continue }
            for dx in -3...3 {
                let nx = x + dx
                if nx < 0 || nx >= width { continue }
                affected[ny * width + nx] = true
            }
        }
    }
}

// Alpha-matting projection along B -> F in exterior ∪ edgeZone
let bf = RGB(r: F.r - B.r, g: F.g - B.g, b: F.b - B.b)
let bfDot = bf.r * bf.r + bf.g * bf.g + bf.b * bf.b

for y in 0..<height {
    for x in 0..<width {
        let idx = y * width + x
        let pIdx = idx * 4
        if !affected[idx] {
            pixels[pIdx + 3] = 255
            continue
        }
        let c = getRGB(x, y)
        let cbDot = (c.r - B.r) * bf.r + (c.g - B.g) * bf.g + (c.b - B.b) * bf.b
        let t = clamp(cbDot / bfDot, min: 0.0, max: 1.0)
        if t < 0.04 {
            pixels[pIdx] = 0
            pixels[pIdx + 1] = 0
            pixels[pIdx + 2] = 0
            pixels[pIdx + 3] = 0
        } else if t < 0.96 {
            pixels[pIdx] = UInt8(clamp((F.r * t).rounded(), min: 0, max: 255))
            pixels[pIdx + 1] = UInt8(clamp((F.g * t).rounded(), min: 0, max: 255))
            pixels[pIdx + 2] = UInt8(clamp((F.b * t).rounded(), min: 0, max: 255))
            pixels[pIdx + 3] = UInt8(clamp((t * 255.0).rounded(), min: 0, max: 255))
        } else {
            pixels[pIdx + 3] = 255
        }
    }
}

guard let mattedImage = readCtx.makeImage() else {
    fatalError("Failed to create matted CGImage")
}

// Step B: Find tight bounding box of pixels with alpha > 0
var minX = width, minY = height, maxX = -1, maxY = -1
for y in 0..<height {
    for x in 0..<width {
        let a = pixels[(y * width + x) * 4 + 3]
        if a > 0 {
            if x < minX { minX = x }
            if y < minY { minY = y }
            if x > maxX { maxX = x }
            if y > maxY { maxY = y }
        }
    }
}

let bboxW = maxX - minX + 1
let bboxH = maxY - minY + 1
let side = Swift.max(bboxW, bboxH)
print("Tight foreground bbox: x=\(minX)...\(maxX) (\(bboxW)), y=\(minY)...\(maxY) (\(bboxH)), normalized square side=\(side)")

guard let croppedRaw = mattedImage.cropping(to: CGRect(x: minX, y: minY, width: bboxW, height: bboxH)) else {
    fatalError("Failed to crop matted image")
}

// Center into exact square canvas of size `side x side`
let tightLogo: CGImage
if bboxW == side && bboxH == side {
    tightLogo = croppedRaw
} else {
    guard let sqCtx = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("Failed to allocate square crop context")
    }
    sqCtx.clear(CGRect(x: 0, y: 0, width: side, height: side))
    let ox = Double(side - bboxW) / 2.0
    let oy = Double(side - bboxH) / 2.0
    sqCtx.draw(croppedRaw, in: CGRect(x: ox, y: oy, width: Double(bboxW), height: Double(bboxH)))
    guard let sqImg = sqCtx.makeImage() else {
        fatalError("Failed to create normalized square logo")
    }
    tightLogo = sqImg
}

let tightLogoURL = assetsDir.appendingPathComponent("veyo-logo.png")
try savePNG(tightLogo, to: tightLogoURL)
print("Saved tight transparent logo: \(tightLogoURL.path) (\(tightLogo.width)x\(tightLogo.height))")

// Step C: Generate scaled variants
struct IconSpec {
    let filename: String
    let canvas: Int
    let body: Int
    let idiomSize: String
    let scale: String
}

let appIconSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", canvas: 16, body: 15, idiomSize: "16x16", scale: "1x"),
    IconSpec(filename: "icon_16x16@2x.png", canvas: 32, body: 30, idiomSize: "16x16", scale: "2x"),
    IconSpec(filename: "icon_32x32.png", canvas: 32, body: 30, idiomSize: "32x32", scale: "1x"),
    IconSpec(filename: "icon_32x32@2x.png", canvas: 64, body: 52, idiomSize: "32x32", scale: "2x"),
    IconSpec(filename: "icon_128x128.png", canvas: 128, body: 104, idiomSize: "128x128", scale: "1x"),
    IconSpec(filename: "icon_128x128@2x.png", canvas: 256, body: 206, idiomSize: "128x128", scale: "2x"),
    IconSpec(filename: "icon_256x256.png", canvas: 256, body: 206, idiomSize: "256x256", scale: "1x"),
    IconSpec(filename: "icon_256x256@2x.png", canvas: 512, body: 412, idiomSize: "256x256", scale: "2x"),
    IconSpec(filename: "icon_512x512.png", canvas: 512, body: 412, idiomSize: "512x512", scale: "1x"),
    IconSpec(filename: "icon_512x512@2x.png", canvas: 1024, body: 824, idiomSize: "512x512", scale: "2x"),
]

let appiconsetDir = assetsDir.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
let tempIconsetDir = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon_\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: appiconsetDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: tempIconsetDir, withIntermediateDirectories: true)

var cachedBySize = [String: CGImage]()
for spec in appIconSpecs {
    let key = "\(spec.canvas)_\(spec.body)"
    let rendered: CGImage
    if let cached = cachedBySize[key] {
        rendered = cached
    } else {
        rendered = try renderScaledIcon(from: tightLogo, canvasSize: spec.canvas, bodySize: spec.body, colorSpace: srgb)
        cachedBySize[key] = rendered
    }
    try savePNG(rendered, to: appiconsetDir.appendingPathComponent(spec.filename))
    try savePNG(rendered, to: tempIconsetDir.appendingPathComponent(spec.filename))
}

// Write Xcode Contents.json
let contentsImages: [[String: String]] = appIconSpecs.map { spec in
    [
        "filename": spec.filename,
        "idiom": "mac",
        "scale": spec.scale,
        "size": spec.idiomSize,
    ]
}
let contentsObj: [String: Any] = [
    "images": contentsImages,
    "info": [
        "author": "xcode",
        "version": 1,
    ],
]
let contentsData = try JSONSerialization.data(withJSONObject: contentsObj, options: [.prettyPrinted, .sortedKeys])
try contentsData.write(to: appiconsetDir.appendingPathComponent("Contents.json"))
print("Generated AppIcon.appiconset at: \(appiconsetDir.path)")

// Save standalone favicons (16x16 & 32x32 at 93.75% scale)
let favicon16 = cachedBySize["16_15"]!
let favicon32 = cachedBySize["32_30"]!
let favicon16URL = assetsDir.appendingPathComponent("veyo-favicon-16.png")
let favicon32URL = assetsDir.appendingPathComponent("veyo-favicon-32.png")
try savePNG(favicon16, to: favicon16URL)
try savePNG(favicon32, to: favicon32URL)

// Write multi-image veyo-icon.ico (16x16 + 32x32 PNG payloads)
let icoURL = assetsDir.appendingPathComponent("veyo-icon.ico")
let png16Data = try Data(contentsOf: favicon16URL)
let png32Data = try Data(contentsOf: favicon32URL)
try writeICO(pngEntries: [(16, png16Data), (32, png32Data)], to: icoURL)
print("Generated favicons and ICO at: \(icoURL.path)")

// Compile .icns via iconutil
let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempIconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: tempIconsetDir)

guard proc.terminationStatus == 0 else {
    fatalError("iconutil failed with exit status \(proc.terminationStatus)")
}
print("Compiled macOS AppIcon.icns at: \(icnsURL.path)")
