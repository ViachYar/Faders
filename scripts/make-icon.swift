// Draws the app icon. Usage: swift scripts/make-icon.swift <f|channels|light> <size> <out.png>
import AppKit
import SwiftUI

let ink = LinearGradient(colors: [Color(red: 0.17, green: 0.18, blue: 0.23), Color(red: 0.07, green: 0.07, blue: 0.10)], startPoint: .top, endPoint: .bottom)
let blue = LinearGradient(colors: [Color(red: 0.30, green: 0.62, blue: 1), Color(red: 0.05, green: 0.36, blue: 0.95)], startPoint: .top, endPoint: .bottom)
let sky = Color(red: 0.25, green: 0.60, blue: 1), amber = Color(red: 1, green: 0.62, blue: 0.20)

struct Knob: View {
    var color = Color.white
    var size: CGFloat = 150
    var body: some View {
        Circle().fill(color).frame(width: size, height: size).shadow(color: .black.opacity(0.35), radius: 14, y: 10)
    }
}

/// A track with its lit part and knob. `level` runs from 0 to 1.
struct Fader: View {
    let length: CGFloat, level: CGFloat
    var lit = sky, unlit = Color.white.opacity(0.16), knob = Color.white, width: CGFloat = 64
    var body: some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(unlit).frame(width: width, height: length)
            Capsule().fill(lit).frame(width: width, height: max(width, length * level))
            Knob(color: knob).offset(y: 75 - length * level)
        }
        .frame(width: 150, height: length)
    }
}

/// The letter F: a stem with two faders as its arms.
struct FMark: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Capsule().fill(.white).frame(width: 96, height: 500)
            arm(length: 370, level: 0.72, lit: sky).offset(y: 0)
            arm(length: 370, level: 0.38, lit: amber).offset(y: 200)
            Capsule().fill(.white).frame(width: 96, height: 500)
        }
        .frame(width: 400, height: 500, alignment: .topLeading)
    }
    func arm(length: CGFloat, level: CGFloat, lit: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.16)).frame(width: length, height: 96)
            Capsule().fill(lit).frame(width: length * level + 48, height: 96)
            Knob(size: 142).offset(x: length * level - 23)
        }
        .frame(height: 96).offset(x: 30)
    }
}

struct Icon: View {
    let style: String
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 186, style: .continuous)
                .fill(style == "light" ? AnyShapeStyle(blue) : AnyShapeStyle(ink))
                .overlay(RoundedRectangle(cornerRadius: 186, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            switch style {
            case "f": FMark()
            case "channels":
                HStack(spacing: 40) {
                    Fader(length: 500, level: 0.35)
                    Fader(length: 500, level: 0.82, lit: amber)
                    Fader(length: 500, level: 0.55)
                }
            default:
                HStack(spacing: 40) {
                    ForEach([0.62, 0.28, 0.80], id: \.self) { Fader(length: 500, level: $0, lit: .white, unlit: .white.opacity(0.28)) }
                }
            }
        }
        .frame(width: 1024, height: 1024)
    }
}

let args = CommandLine.arguments
guard args.count == 4, let size = Double(args[2]) else { fatalError("usage: make-icon.swift <style> <size> <out.png>") }
try MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Icon(style: args[1]))
    renderer.scale = size / 1024
    let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: args[3]))
}
