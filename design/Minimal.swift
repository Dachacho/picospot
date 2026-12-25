// Run with swift -swift-version 6 design/Minimal.swift
// Silent AppKit design study. No Spotify credentials, network, audio or timers.
// Type to filter, use arrows and Return, or press Command-K for the action panel.
// --export writes Minimal.png. --check runs isolated interaction and layout checks.
import AppKit

struct Song {
    let title, artist: String
    let seconds: Int
    init(_ title: String, _ artist: String, _ seconds: Int) {
        self.title = title
        self.artist = artist
        self.seconds = seconds
    }
}
let tracks = [
    Song("Intro", "The xx", 127),
    Song("Nights", "Frank Ocean", 307),
    Song("On the Nature of Daylight", "Max Richter", 371),
    Song("Everything In Its Right Place", "Radiohead", 251),
    Song("Apocalypse", "Cigarettes After Sex", 290),
    Song("Space Song", "Beach House", 320)
]
func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

// Fixed, locally drawn sample sleeves, plus a studio backdrop for the comparison.
@MainActor func bitmap(_ width:Int, _ height:Int, _ scale:Int = 2, draw:()->Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width*scale,pixelsHigh:height*scale,
        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
        bytesPerRow:0,bitsPerPixel:0)!
    rep.size = NSSize(width:width,height:height)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep:rep)!.cgContext
    ctx.translateBy(x:0,y:CGFloat(height))
    ctx.scaleBy(x:1,y:-1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

@MainActor func texture(_ id:Int, size:Int = 80) -> NSImage {
    let back = id < 0
    let w = back ? 1624 : size, h = back ? 1176 : size
    let rep = bitmap(w,h,1) { NSColor.black.setFill(); NSMakeRect(0,0,CGFloat(w),CGFloat(h)).fill() }
    var seed: UInt32 = 78
    func noise() -> Double {
        seed = seed &* 1664525 &+ 1013904223
        return Double(seed >> 16) / 65536 - 0.5
    }
    for j in 0..<h {
        let y = Double(j)/Double(h)
        for i in 0..<w {
            let x = Double(i)/Double(w)
            let p = rep.bitmapData! + j * rep.bytesPerRow + i * 4
            let grain = noise() * (back ? 4 : 36)
            let dx = x-0.5, dy = y-0.5
            var r = 0.0, g = 0.0, b = 0.0
            switch id {
            case -1:
                let a = y - 0.38 + 0.48*x - 0.1*sin(6*x)
                let t = y - 1.05 + 0.75*x + 0.14*sin(5*x+0.7)
                let l = 9 + 58*exp(-abs(a)*6) + 16*exp(-abs(t)*4)
                    + (a < 0 ? 48*exp(a*47) : 0) + (t > 0 ? 59*exp(-t*12) : 0)
                r = l*0.95; g = l*0.98; b = l*1.05 + 3
            case 0:
                let f = abs(abs(dx)-abs(dy)) < 0.12 && max(abs(dx),abs(dy)) < 0.34
                r = f ? 232:11; g = r; b = r
            case 1:
                let v = 1 - min(1,hypot(dx+0.18,dy*0.9-0.14)*1.42)
                r = 45+210*v; g = 37+121*v*v; b = 58+50*v
                if y > 0.8+0.08*sin(5*x) { r = 24; g = 21; b = 24 }
                if hypot(dx+0.21,dy-0.13)<0.125 { r = 255; g = 201; b = 130 }
            case 2:
                let t = 0.51 + sin(x*8)*0.03 - 0.14*x
                let v = (y < t ? 213-102*y : 53+55*sin(x*6+y*12)+31*noise())
                r = v*0.83; g = v*0.94; b = v
            case 3:
                let d = y - 0.58 - 0.12*sin(x*7.2) - 0.09*sin(x*16) - 0.035*noise()
                let v = d > 0 ? 33+28*sin(x*21):180+50*sin(x*3-y*6)
                r = v*0.94; g = v; b = v+5
                if abs(d)<0.033 {r = 175; g = 49; b = 23}
            case 4:
                let v = 14 + 148*exp(-abs(dx+0.14*cos(6*y))*10)*exp(-dy*dy*10)
                r = v; g = v; b = v
            default:
                let v = sin(x*14+sin(y*11)+noise())*sin(y*12+dx*7+noise())
                r = 109+90*v; g = 26+30*v; b = 28+15*v
            }
            p[0] = UInt8(clamping:Int(r+grain))
            p[1] = UInt8(clamping:Int(g+grain))
            p[2] = UInt8(clamping:Int(b+grain))
        }
    }
    return NSImage(cgImage:rep.cgImage!,size:rep.size)
}

@MainActor final class Preview: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var context: CGContext { NSGraphicsContext.current!.cgContext }
    let backdrop = texture(-1)
    let art = tracks.indices.map { texture($0) }
    var featured = texture(1,size:128)
    let ink = color(0xf5f5f4), muted = color(0xa9a9ab), faint = color(0x969698)
    let line = color(0xffffff,0.095)
    var current = 1, selected = 0, active = 0, command = 0
    var query = ""
    var playing = true, actionsOpen = false, shuffle = false, looping = false, onlyLiked = true
    var liked = Set(tracks.indices)
    var position = 102.0/307, volume = 0.65
    var side = 0
    var slider: ((CGFloat)->Void)?
    struct Target {
        let area: NSRect
        let drag: Bool
        let callback: (CGFloat)->Void
    }
    var buttons: [Target] = []
    var results: [Int] {
        tracks.indices.filter { i in
            (query.isEmpty ? (!onlyLiked || liked.contains(i)) :
                "\(tracks[i].title) \(tracks[i].artist)".localizedCaseInsensitiveContains(query))
        }
    }
    var song: Song {tracks[current]}
    func clock(_ seconds:Int)->String {String(format:"%d:%02d",seconds/60,seconds%60)}
    func play(_ i:Int) {
        if i == current {playing.toggle();return}
        current = (i+tracks.count)%tracks.count
        featured = texture(current,size:128)
        playing = true
        position = 0
    }
    func toggleLike() {
        if !liked.insert(current).inserted { liked.remove(current) }
        selected = min(selected,max(0,results.count-1))
    }
    func action(_ n:Int) {
        switch n {
        case 0: toggleLike()
        case 1: shuffle.toggle()
        case 2: looping.toggle()
        case 3: volume = volume > 0 ? 0 : 0.65
        default: break
        }
    }
    func openActions() { actionsOpen.toggle(); command = 0; needsDisplay = true }
    func key(_ s:String) {
        defer { needsDisplay = true }
        switch s {
        case "esc":
            if actionsOpen {actionsOpen = false}
            else { query = ""; selected = 0 }
        case "up","down":
            let d = s == "up" ? -1 : 1
            if actionsOpen { command = max(0,min(3,command+d)) }
            else { selected = max(0,min(results.count-1,selected+d)) }
        case "enter":
            if actionsOpen {action(command)}
            else if results.indices.contains(selected) {play(results[selected])}
        case "tab": active = 1-active
        case "actions": openActions()
        case "backspace":
            if !query.isEmpty && !actionsOpen {query.removeLast();selected = 0}
        case " " where query.isEmpty: playing.toggle()
        default:
            if !actionsOpen && query.count<40 {query += s;selected = 0}
        }
    }
    override func performKeyEquivalent(with e:NSEvent)->Bool {
        if e.modifierFlags.contains(.command) {
            switch e.charactersIgnoringModifiers {
            case "k": key("actions"); return true
            case "q": NSApp.terminate(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with:e)
    }
    override func keyDown(with e:NSEvent) {
        if let s = [53:"esc",126:"up",125:"down",36:"enter",48:"tab",51:"backspace"][Int(e.keyCode)] {key(s)}
        else if let chars = e.characters, !e.modifierFlags.contains(.command), chars.first?.isLetter == true || chars == " " || chars.first?.isNumber == true {key(chars)}
    }
    func target(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat, drag:Bool = false, _ f:@escaping (CGFloat)->Void) {
        buttons.append(Target(area:NSMakeRect(x+44+384*CGFloat(side),54+y,w,h), drag:drag,callback:f))
    }
    func click(_ p:NSPoint) {
        let column = p.x < 406 ? 0:1
        if actionsOpen && column != active {actionsOpen = false}
        active = column
        if let t = buttons.last(where:{$0.area.contains(p)}) {
            let f: (CGFloat)->Void = { x in t.callback(min(1,max(0,(x-t.area.minX)/t.area.width))) }
            f(p.x)
            if t.drag {slider = f}
        } else {actionsOpen = false}
        needsDisplay = true
    }
    override func mouseDown(with e:NSEvent) {click(convert(e.locationInWindow,from:nil))}
    override func mouseDragged(with e:NSEvent) {slider?(convert(e.locationInWindow,from:nil).x); needsDisplay = true}
    override func mouseUp(with e:NSEvent) {slider = nil}
    func rounded(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat)->NSBezierPath {
        NSBezierPath(roundedRect:NSMakeRect(x,y,w,h),xRadius:r,yRadius:r)
    }
    func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat,_ c:NSColor,_ edge:NSColor?=nil) {
        let path = rounded(x,y,w,h,r)
        c.setFill();path.fill()
        if let edge {edge.setStroke();path.lineWidth = 0.7;path.stroke()}
    }
    func text(_ value:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ c:NSColor,
              _ weight:NSFont.Weight = .regular,_ width:CGFloat = 320,_ align:NSTextAlignment = .left,
              numbers:Bool = false, serif:Bool = false, tracking:CGFloat? = nil) {
        var font = numbers ? NSFont.monospacedDigitSystemFont(ofSize:size,weight:weight)
                           : NSFont.systemFont(ofSize:size,weight:weight)
        if serif, let desc = font.fontDescriptor.withDesign(.serif) { font = NSFont(descriptor:desc,size:size)! }
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        var attrs: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:c,.paragraphStyle:style]
        if let tracking { attrs[.kern] = tracking }
        let h = ceil(font.ascender-font.descender+font.leading)
        (value as NSString).draw(in:NSMakeRect(x,y-h/2,width,h+2),withAttributes:attrs)
    }
    func symbol(_ name:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ c:NSColor,_ weight:NSFont.Weight = .medium) {
        let config = NSImage.SymbolConfiguration(pointSize:size,weight:weight)
            .applying(.init(paletteColors:[c]))
        guard let img = NSImage(systemSymbolName:name,accessibilityDescription:nil)?.withSymbolConfiguration(config) else {return}
        img.draw(in:NSMakeRect(x-img.size.width/2,y-img.size.height/2,img.size.width,img.size.height),
                 from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    }
    func mono(_ s:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ c:NSColor,_ size:CGFloat = 11,_ align:NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(in:NSMakeRect(x,y-ceil(size*1.22)/2,width,18),withAttributes:
            [.font:NSFont.monospacedSystemFont(ofSize:size,weight:.regular),.foregroundColor:c,.paragraphStyle:style])
    }
    func image(_ img:NSImage,_ rect:NSRect) {
        img.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    }
    func cover(_ i:Int,_ x:CGFloat,_ y:CGFloat,_ n:CGFloat,_ radius:CGFloat) {
        context.saveGState()
        rounded(x,y,n,n,radius).addClip()
        image(n > 40 ? featured : art[i],NSMakeRect(x,y,n,n))
        context.restoreGState()
        box(x,y,n,n,radius,.clear,color(0xffffff,0.13))
    }
    func mark(_ x:CGFloat,_ y:CGFloat,_ c:NSColor) {
        for (i,h) in [6,14,10,5].enumerated() {
            let height = playing ? CGFloat(h) : 3
            box(x+CGFloat(i)*3.6,y-height/2,2,height,0.7,c)
        }
    }
    func keys(_ x:CGFloat,_ y:CGFloat) {
        for (i,k) in ["⌘","K"].enumerated() {
            let left = x+CGFloat(i)*20
            box(left,y-8.5,17,17,3.5,color(0xffffff,0.06),line)
            text(k,left,y,10.5,muted,.medium,17,.center)
        }
    }
    func search(_ y:CGFloat) {
        symbol("magnifyingglass",27,y,14,muted,.regular)
        text(query.isEmpty ? "Search music…" : query,46,y,side == 0 ? 16:14,query.isEmpty ? faint:ink,.regular,176)
        if query.isEmpty {
            text(onlyLiked ? "Liked Songs":"All Songs",224,y,12,muted,.medium,80,.right)
            symbol("chevron.down",316,y,9,muted)
        } else {symbol("xmark.circle.fill",313,y,13,muted)}
        target(222,y-16,108,32) { [unowned self] _ in
            if self.query.isEmpty {self.onlyLiked.toggle()} else {self.query = ""}
            self.selected = 0
        }
    }
    func transport(_ x:CGFloat,_ y:CGFloat,_ step:CGFloat) {
        for i in -1...1 {
            let cx = x + CGFloat(i)*step
            let icon = i == 0 ? (playing ? "pause.fill":"play.fill") : (i<0 ? "backward.fill":"forward.fill")
            symbol(icon,cx,y,i == 0 ? 16:13,i == 0 ? ink:color(0xd8d8da))
            target(cx-15,y-16,30,32) { [unowned self] _ in self.play(self.current+i) }
        }
    }
    func songs(_ top:CGFloat,_ step:CGFloat) {
        if results.isEmpty { text("No songs found",20,top+step,13,muted) }
        for (j,i) in results.enumerated() {
            let s = tracks[i], y = top+CGFloat(j)*step
            let focus = j == selected && !actionsOpen
            if focus {box(9,y-step/2+1,322,step-2,side == 0 ? 9:5,color(0xffffff,0.083))}
            if side == 0 {
                cover(i,19,y-16,32,5)
                text(s.title,63,y-7,13.5,ink,.medium,211)
                text(s.artist,63,y+9,11.8,muted,.regular,212)
                if i == current {mark(302,y,ink)}
                else if focus {symbol("return",309,y,11,muted)}
                else { text(clock(s.seconds),284,y,11.5,faint,.regular,36,.right,numbers:true) }
            } else {
                if i == current {mark(19,y,color(0xff9665))}
                else {mono(String(format:"%02d",j+1),19,y,20,faint,10.5)}
                let w = min(131,ceil(s.artist.size(withAttributes:[.font:NSFont.systemFont(ofSize:11.5)]).width)+5)
                text(s.title,47,y,13.2,ink,.regular,263-w)
                text(s.artist,320-w,y,11.5,muted,.regular,w,.right)
            }
            target(9,y-step/2,322,step) { [unowned self] _ in self.selected = j; self.play(i) }
        }
    }
    func progress(_ y:CGFloat, ticks:Bool) {
        let t = clock(Int(round(Double(song.seconds)*position)))
        if ticks {
            for i in 0..<71 {
                let on = i == Int(position*70)
                let h:CGFloat = on ? 15 : (i%5 == 0 ? 9:6)
                box(19+CGFloat(i)*4.3,y-h/2,1.5,h,0.5,on ? color(0xff9665) : (i<Int(position*70) ? ink : color(0x484849)))
            }
            mono(t,19,y+21,44,muted)
            mono(clock(song.seconds),276,y+21,45,muted,11,.right)
            target(19,y-9,302,18,drag:true) { [unowned self] in self.position = $0 }
        } else {
            text(t,18,y,11,muted,.regular,32,.left,numbers:true)
            text(clock(song.seconds),290,y,11,muted,.regular,32,.right,numbers:true)
            box(56,y-1.25,228,2.5,1.25,color(0xffffff,0.17))
            box(56,y-1.25,228*position,2.5,1.25,ink)
            target(56,y-10,228,20,drag:true) { [unowned self] in self.position = $0 }
        }
    }
    func palette() {
        let gradient = NSGradient(colors:[color(0x29292c,0.89),color(0x161618,0.94)])!
        gradient.draw(in:NSMakeRect(0,0,340,480),angle:90)
        search(29)
        box(0,56,340,0.5,0,line)
        songs(90,51)
        box(0,378,340,0.5,0,color(0xffffff,0.16))
        cover(current,19,395,39,6)
        text(song.title,70,406,14,ink,.semibold,114)
        text(song.artist,70,424,12,muted,.regular,114)
        transport(235,414,36)
        symbol("ellipsis",311,414,15,muted)
        target(294,396,36,36) { [unowned self] _ in self.openActions() }
        progress(455,ticks:false)
    }
    func index() {
        box(0,0,340,480,0,color(0x141414))
        mark(19,25,ink)
        mono("picospot",40,25,120,ink,13)
        text("Actions",229,25,12,muted,.regular,47,.right)
        keys(284,25)
        target(219,6,112,38) { [unowned self] _ in self.openActions() }
        cover(current,19,56,52,4)
        text(song.title,86,72,18,ink,.semibold,192)
        text(song.artist,86,94,13,muted,.regular,186)
        symbol(liked.contains(current) ? "heart.fill":"heart",310,81,14,ink)
        target(291,64,36,36) { [unowned self] _ in self.toggleLike() }
        progress(131,ticks:true)
        transport(170,165,47)
        box(0,197,340,0.5,0,color(0xffffff,0.16))
        search(223)
        songs(263,37)
    }
    func panel() {
        let top:CGFloat = side == 0 ? 189:51
        buttons.removeAll { ($0.area.midX < 406) == (side == 0) }
        box(0,0,340,480,0,color(0x000000,0.40))
        target(0,0,340,480) { [unowned self] _ in self.actionsOpen = false }
        context.saveGState()
        context.setShadow(offset:NSSize(width:0,height:-7),blur:20,color:color(0,0.5).cgColor)
        box(77,top,252,200,13,color(0x262627),color(0xffffff,0.23))
        context.restoreGState()
        text(song.title,93,top+20,12,muted,.medium,173)
        keys(275,top+20)
        let names = [liked.contains(current) ? "Remove from Liked Songs":"Like song","Shuffle","Repeat","Volume"]
        for (i,name) in names.enumerated() {
            let y = top+56+37*CGFloat(i)
            if command == i {box(84,y-17,238,34,7,color(0xffffff,0.085))}
            symbol(["heart","shuffle","repeat",volume > 0 ? "speaker.wave.2":"speaker.slash"][i],103,y,13,ink)
            text(name,124,y,13,ink,.regular,180)
            if i == 0 {symbol("return",303,y,10,muted)}
            if i == 1 || i == 2 {
                text((i == 1 ? shuffle:looping) ? "On":"Off",270,y,12,muted,.regular,39,.right)
            }
            target(84,y-17,238,34) { [unowned self] _ in self.command = i; self.action(i) }
            if i == 3 {
                box(199,y-1.5,107,3,1.5,color(0xffffff,0.2))
                box(199,y-1.5,107*volume,3,1.5,ink)
                box(195+107*volume,y-4,8,8,4,ink)
                target(199,y-12,107,24,drag:true) { [unowned self] in self.volume = $0 }
            }
        }
    }
    override func draw(_ dirtyRect:NSRect) {
        buttons.removeAll()
        image(backdrop,bounds)
        for i in 0...1 {
            side = i
            context.saveGState()
            context.translateBy(x:44+CGFloat(i)*384,y:54)
            let radius:CGFloat = i == 0 ? 18:13
            context.saveGState()
            context.setShadow(offset:NSSize(width:0,height:-12),blur:27,color:color(0,0.65).cgColor)
            box(0,0,340,480,radius,color(0,0.28))
            context.restoreGState()
            context.saveGState()
            rounded(0,0,340,480,radius).addClip()
            if i == 0 {palette()} else {index()}
            if actionsOpen && active == i {panel()}
            context.restoreGState()
            box(0.5,0.5,339,479,radius-0.5,.clear,color(0xffffff,0.23))
            context.restoreGState()
        }
    }
    func render() -> NSBitmapImageRep {bitmap(812,588) {draw(bounds)}}
    func check() throws {
        _ = render()
        precondition(buttons.allSatisfy { button in
            [44,428].contains { NSMakeRect(CGFloat($0),54,340,480).contains(button.area) }
        })
        key("Radio"); precondition(results == [3])
        key("backspace"); key("enter")
        precondition(current == 3 && position == 0)
        key("esc"); key("down"); key("enter")
        precondition(current == 1)
        key(" "); precondition(!playing)
        key(" "); precondition(playing)
        key("tab"); key("actions")
        precondition(active == 1 && actionsOpen)
        _ = render()
        key("enter"); precondition(!results.contains(1))
        key("enter"); precondition(results.contains(1))
        key("down"); key("enter"); precondition(shuffle)
        click(NSPoint(x:680,y:272)); precondition(volume > 0.48 && volume < 0.51)
        slider = nil
        key("esc"); precondition(!actionsOpen)
        _ = render()
        click(NSPoint(x:598,y:185)); precondition(position == 0.5)
        slider?(1000); precondition(position == 1)
        slider = nil
        click(NSPoint(x:355,y:468)); precondition(active == 0 && actionsOpen)
        _ = render()
        click(NSPoint(x:87,y:80)); precondition(!actionsOpen)
        key("esc"); key("up")
        position = 102.0/307
        key("actions")
        if CommandLine.arguments.contains("--proof") {try export("Menu.png")}
        print("Bounds, filter, arrows, playback, actions, volume and scrubbing passed")
    }
    func export(_ file:String) throws {
        try render().representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
    }
}
@MainActor final class Lifecycle: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
}
let app = NSApplication.shared
let view = Preview(frame:NSMakeRect(0,0,812,588))
let life = Lifecycle()
if CommandLine.arguments.contains("--check") {
    try view.check()
} else if CommandLine.arguments.contains("--export") {
    try view.export("Minimal.png")
} else {
    app.setActivationPolicy(.regular)
    app.delegate = life
    let window = NSWindow(contentRect:view.bounds,styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    window.title = "PicoSpot    /    Type to search     ↑ ↓  Select     ↵  Play     ⌘K  Actions     ⇥  Switch"
    window.contentView = view
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
    app.activate(ignoringOtherApps:true)
    app.run()
}
