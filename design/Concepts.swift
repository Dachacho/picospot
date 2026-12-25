// Run from the repository root with swift -swift-version 6 design/Concepts.swift
// A standalone visual study. No player, account, timers or app dependencies.
// Click tracks, transport, heart, speaker or timeline. Use --export to render the comparison.
import AppKit
let music = [
 ("A Walk","Tycho","Dive",316),
 ("Kerala","Bonobo","Migration",237),
 ("Glue","Bicep","Bicep",269),
 ("Two Thousand and Seventeen","Four Tet","New Energy",252),
 ("Open Eye Signal","Jon Hopkins","Immunity",482),
 ("Dayvan Cowboy","Boards of Canada","The Campfire Headphase",300)
]

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

// Local sample art for six records. No network or Spotify account required.
@MainActor func cover(_ i: Int, _ pixels: Int) -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,
        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
        bytesPerRow:0,bitsPerPixel:0)!
    rep.size = NSSize(width:100,height:100)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)
    let rect = NSMakeRect(0,0,100,100)
    func wash(_ a:Int, _ b:Int) { NSGradient(starting:color(a),ending:color(b))!.draw(in:rect,angle:90) }
    func sun(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat,_ c:Int) {
        color(c).setFill()
        NSBezierPath(ovalIn:NSMakeRect(x-r,y-r,2*r,2*r)).fill()
    }
    func ridge(_ h:CGFloat,_ seed:CGFloat,_ c:Int) {
        let path = NSBezierPath()
        path.move(to:.zero)
        for j in 0...100 {
            let x = CGFloat(j)
            let y = h + 8*sin(x/21+seed) + 3*sin(x/8+seed) + sin(x/2.8) + sin(x*1.68)*0.65
            path.line(to:NSPoint(x:x,y:y))
        }
        path.line(to:NSPoint(x:100,y:0))
        color(c).setFill()
        path.fill()
    }
    switch i {
    case 0:
        wash(0xff9c5e,0xffe8ba)
        sun(54,58,28,0xf34619)
        ridge(39,1.1,0xe7753a)
        ridge(33,2.5,0x9c4431)
        ridge(23,5,0x412431)
        ridge(11,2,0x1e1b26)
    case 1:
        wash(0x548b91,0xece6ce)
        sun(68,70,12,0xfff3ce)
        for j in 0..<6 {ridge(CGFloat(60-j*11),CGFloat(j)*1.8,[0x8da9a2,0x669095,0x3c7379,0x1d5762,0x0b3843,0x032328][j])}
    case 2:
        wash(0x301440,0x140c26)
        for j in 0..<28 {
            let t = CGFloat(j)
            let path = NSBezierPath(ovalIn:NSMakeRect(-8+t*1.62,8+sin(t/5)*12,67-t*0.8,81-t*0.8))
            path.lineWidth = 1.5
            color(0xff4934).blended(withFraction:t/28,of:color(0xdcabff))!.setStroke()
            path.stroke()
        }
    case 3:
        wash(0xcbbda0,0xfff8da)
        for j in 0..<96 {
            let t = CGFloat(j)*2.4
            let r = sqrt(CGFloat(j))*4
            sun(50+r*sin(t),50+r*cos(t),3.6,[0x264640,0x83905d,0xaf501f,0x202e24][j%4])
        }
    case 4:
        wash(0x3729bd,0x0a0a26)
        for j in 0..<9 {
            let r = CGFloat(j)*4
            color(0x90eaff,0.88).setStroke()
            let path = NSBezierPath(ovalIn:NSMakeRect(10+r,10+r,80-2*r,80-2*r))
            path.lineWidth = 0.7 + r/18
            path.stroke()
        }
    default:
        wash(0xf49464,0x657c91)
        sun(36,38,17,0xffdeb0)
        ridge(30,2,0x4b4053)
        ridge(16,1,0x272130)
    }
    NSGraphicsContext.restoreGraphicsState()
    var seed = UInt32(48)
    for y in 0..<pixels {
        for x in 0..<pixels {
            seed = seed &* 1664525 &+ 1013904223
            let p = rep.bitmapData! + y * rep.bytesPerRow + x * 4
            for channel in 0..<3 { p[channel] = UInt8(clamping:Int(p[channel])+Int(seed>>27)-16) }
        }
    }
    return NSImage(cgImage:rep.cgImage!,size:.init(width:pixels,height:pixels))
}

@MainActor
final class Study: NSView {
    override var isFlipped: Bool { true }
    var context: CGContext { NSGraphicsContext.current!.cgContext }
    let art = music.indices.map {cover($0,80)}
    var large = cover(0,128)
    var index = 0
    var playing = true
    var liked = Set(music.indices)
    var position = 88.0 / 316
    var volume = 0.65
    var shuffle = false
    var loop = false
    var volumePanel: Int?
    var actions: [(NSRect, (CGFloat) -> Void)] = []
    var drag: ((CGFloat) -> Void)?
    var origin: CGFloat = 0
    let ink = color(0xf7f8f8), dim = color(0xa5a8ae), green = color(0x74e6b1)
    let paper = color(0xfaf8f2), black = color(0x232321), gray = color(0x706f69)
    var accent: NSColor { color([0xffb080,0x92dfda,0xeeb3ff,0xc8da8d,0xadbfff,0xffbf96][index]) }
    var song: (String,String,String,Int) { music[index] }
    func clock(_ s: Int) -> String { String(format:"%d:%02d",s/60,s%60) }
    func hit(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ body:@escaping (CGFloat)->Void) {
        let area = NSMakeRect(origin+x,76+y,w,h)
        actions.append((area,{ body(max(0,min(1,($0-area.minX)/w))) }))
    }
    func select(_ i:Int) {
        let next = (i+music.count)%music.count
        if next == index {playing.toggle();return}
        index = next
        large = cover(index,128)
        playing = true
        position = 0
    }
    override func mouseDown(with event:NSEvent) {
        click(convert(event.locationInWindow,from:nil))
    }
    func click(_ p:NSPoint) {
        let target = actions.last { $0.0.contains(p) }
        let previousPanel = volumePanel
        volumePanel = nil
        target?.1(p.x)
        if previousPanel == volumePanel, let target, target.0.height > 20 {volumePanel = nil}
        if let target, target.0.height <= 20 {drag = target.1}
        needsDisplay = true
    }
    override func mouseDragged(with event:NSEvent) {
        drag?(convert(event.locationInWindow,from:nil).x)
        needsDisplay = true
    }
    override func mouseUp(with event:NSEvent) { drag = nil }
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
    func sleeve(_ i:Int,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ r:CGFloat) {
        context.saveGState()
        rounded(x,y,size,size,r).addClip()
        let img = size>40 ? large : art[i]
        img.draw(in:NSMakeRect(x,y,size,size),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        context.restoreGState()
        box(x,y,size,size,r,.clear,color(0xffffff,0.15))
    }
    func bars(_ x:CGFloat,_ y:CGFloat,_ c:NSColor) {
        for (j,h) in [6,13,9,5].enumerated() {
            let ht = playing ? CGFloat(h) : 3
            box(x+CGFloat(j)*3.5,y-ht/2,2,ht,1,c)
        }
    }
    func row(_ i:Int,_ y:CGFloat,_ style:Int) {
        let s = music[i], active = i == index, light = style==2
        let detail = light ? gray : dim
        let fg = light ? black : ink
        let tint = [green,accent,color(0xb0461e)][style]
        let size:CGFloat = light ? 32 : 36
        let x:CGFloat = light ? 60 : 66
        if active {
            box(10,y-(light ? 21:23),320,light ? 42:46,9,tint.withAlphaComponent(light ? 0.09:0.085))
        }
        sleeve(i,18,y-size/2,size,6)
        text(s.0,x,y-7,13,active ? tint:fg,.semibold,211)
        text(style == 0 ? "\(s.1)  ·  \(s.2)" : s.1,x,y+9,11.5,detail,.regular,217)
        if active { bars(273,y,tint) }
        text(clock(s.3),288,y,11.5,active ? tint:detail,.medium,33,.right,numbers:true)
        hit(10,y-21,320,42) { [unowned self]  _ in self.select(i) }
    }
    func heart(_ x:CGFloat,_ y:CGFloat,_ c:NSColor) {
        symbol(liked.contains(index) ? "heart.fill":"heart",x,y,16,c)
        hit(x-14,y-14,28,28) { [unowned self] _ in
            if !self.liked.insert(self.index).inserted {self.liked.remove(self.index)}
        }
    }
    func timeline(_ y:CGFloat,_ c:NSColor,_ secondary:NSColor) {
        text(clock(Int(round(position * CGFloat(song.3)))),16,y,10.5,secondary,.medium,30,.center,numbers:true)
        text(clock(song.3),294,y,10.5,secondary,.medium,30,.center,numbers:true)
        box(54,y-1.5,232,3,1.5,color(0xffffff,0.20))
        box(54,y-1.5,232*position,3,1.5,c)
        box(50.5+232*position,y-3.5,7,7,3.5,c)
        hit(54,y-9,232,18) { [unowned self] amount in self.position = amount}
    }
    func transport(_ y:CGFloat,_ cx:CGFloat,_ radius:CGFloat,_ fill:NSColor,_ inside:NSColor,_ step:CGFloat) {
        box(cx-radius,y-radius,2*radius,2*radius,radius,fill)
        symbol(playing ? "pause.fill":"play.fill",cx+(playing ? 0:1),y,16,inside,.bold)
        for j in -1...1 {
            let x = cx+CGFloat(j)*step
            if j != 0 {symbol(j<0 ? "backward.fill":"forward.fill",x,y,16,ink,.semibold)}
            hit(x-18,y-18,36,36) { [unowned self] _ in self.select(self.index+j)}
        }
    }
    func modes(_ x:CGFloat,_ x2:CGFloat,_ y:CGFloat,_ c:NSColor,_ muted:NSColor) {
        symbol("shuffle",x,y,13,shuffle ? c:muted)
        symbol("repeat",x2,y,13,loop ? c:muted)
        hit(x-13,y-13,26,26) { [unowned self] _ in self.shuffle.toggle()}
        hit(x2-13,y-13,26,26) { [unowned self] _ in self.loop.toggle()}
    }
    func speaker(_ x:CGFloat,_ y:CGFloat,_ style:Int,_ c:NSColor) {
        symbol(volume == 0 ? "speaker.slash.fill":"speaker.wave.2.fill",x,y,13,c)
        hit(x-13,y-13,26,26) { [unowned self] _ in self.volumePanel = style}
        if volumePanel == style {
            let left = style == 1 ? x-145 : x-74
            let y = style == 1 ? y+29.5 : y
            box(left,y-45,130,31,10,color(0x37383a),color(0xffffff,0.23))
            box(left+14,y-31,102,3,1.5,color(0xffffff,0.2))
            box(left+14,y-31,102*volume,3,1.5,ink)
            box(left+10+102*volume,y-33.5,8,8,4,ink)
            hit(left+14,y-39,102,19) { [unowned self] amount in self.volume = amount;self.volumePanel = style}
        }
    }
    func graphite() {
        box(0,0,340,480,0,color(0x191b1f))
        box(14,14,278,33,9,color(0x272a2f),color(0xffffff,0.095))
        symbol("magnifyingglass",31,30,13,dim)
        text("Search tracks, albums, artists",46,30,12.5,dim)
        text("⌘F",255,30,11,dim,.medium,26,.right)
        symbol("gearshape",313,30,15,dim)
        symbol("music.note.list",33,69,13,dim)
        text("Playlists",49,69,13,dim,.medium)
        symbol("heart.fill",128,69,12,green)
        text("Liked Songs",144,69,13,ink,.semibold)
        box(119,86,101,2,1,green)
        box(0,88,340,0.5,0,color(0xffffff,0.12))
        for i in 0..<5 {row(i,119+CGFloat(i)*48,0)}
        box(0,342,340,138,0,color(0x24272b))
        box(0,342,340,0.6,0,color(0xffffff,0.15))
        sleeve(index,18,356,46,8)
        text(song.0,76,369,15.5,ink,.semibold,180)
        text(song.1,76,388,12.5,dim,.regular,180)
        heart(309,379,green)
        timeline(416,green,dim)
        transport(450,170,19,ink,black,52)
        modes(60,280,450,green,dim)
        speaker(272,379,0,dim)
    }
    func sleevePlayer() {
        box(0,0,340,480,0,color(0x191719))
        let shade = color([0x85432c,0x26545b,0x6a3369,0x4a5431,0x343075,0x63393d][index])
        let gradient = NSGradient(colors:[shade,color(0x1c191a)])!
        gradient.draw(fromCenter:NSPoint(x:71,y:31),radius:0,toCenter:NSPoint(x:71,y:31),radius:251,options:.drawsAfterEndingLocation)
        let warm = color(0xe0d1c9)
        bars(20,24,accent)
        text("NOW PLAYING",41,24,9.5,ink,.semibold,150,.left,tracking:1.05)
        symbol("gearshape",311,24,14,warm)
        // A sliver of vinyl behind the square cover.
        box(47,48,76,76,38,color(0x100f10),color(0xffffff,0.2))
        for j in 1...10 {
            let d = CGFloat(j)*2.3
            box(47+d,48+d,76-2*d,76-2*d,38-d,.clear,color(0xffffff,j%3 == 0 ? 0.19:0.08))
        }
        box(71,72,28,28,14,accent)
        sleeve(index,19,45,82,7)
        let longTitle = song.0.size(withAttributes:[.font:NSFont.systemFont(ofSize:22,weight:.bold)]).width > 151
        if longTitle {
            let words = song.0.split(separator:" ")
            let mid = words.count / 2
            text(words.prefix(mid).joined(separator:" "),139,55,16,ink,.bold,151)
            text(words.dropFirst(mid).joined(separator:" "),139,74,16,ink,.bold,151)
        } else {
            text(song.0,139,67,22,ink,.bold,151)
        }
        text(song.1,139,longTitle ? 96:91,14,ink,.medium,170)
        text(song.2,139,longTitle ? 115:111,12,warm,.regular,170)
        heart(311,67,accent)
        timeline(148,accent,warm)
        modes(57,283,185,accent,warm)
        transport(185,170,21,accent,color(0x231813),57)
        speaker(273,24,1,warm)
        box(0,219,340,262,0,color(0x191719))
        box(0,219,340,0.7,0,color(0xffffff,0.12))
        text("Liked Songs",19,249,17,ink,.bold)
        symbol("chevron.down",133,249,10,dim,.bold)
        box(215,234,107,29,14.5,color(0xffffff,0.073),color(0xffffff,0.08))
        symbol("magnifyingglass",235,248.5,12,dim)
        text("Search",250,248.5,12.5,dim,.medium)
        for i in 0..<4 {row(i,294+CGFloat(i)*49,1)}
    }
    func linen() {
        box(0,0,340,480,0,paper)
        text("Liked Songs",18,32,24,black,.bold,190,.left,serif:true)
        symbol("chevron.down",176,34,11,gray,.bold)
        symbol("magnifyingglass",271,32,16,black)
        symbol("gearshape",311,32,16,black)
        box(18,60,304,0.7,0,color(0x25261d,0.17))
        for i in 0..<6 {row(i,90+CGFloat(i)*45,2)}
        box(10,350,320,120,16,color(0x252422))
        sleeve(index,23,363,42,6)
        text(song.0,76,375,14,ink,.semibold,112)
        text(song.1,76,393,12,color(0xcac7c1),.regular,112)
        transport(384,257,17,paper,black,43)
        timeline(420,accent,color(0xcac7c1))
        modes(79,120,447,accent,color(0xcac7c1))
        heart(38,447,accent)
        symbol("speaker.wave.2.fill",188,447,12,color(0xcac7c1))
        box(207,445.5,101,3,1.5,color(0xffffff,0.25))
        box(207,445.5,101*volume,3,1.5,paper)
        hit(207,438,101,18) { [unowned self] amount in self.volume = amount}
    }
    override func draw(_ dirtyRect:NSRect) {
        actions.removeAll()
        color(0xe4e4e6).setFill()
        bounds.fill()
        let names = ["Graphite","Sleeve","Linen"]
        let captions = ["Five tracks  ·  Search always in view","Four tracks  ·  Artwork-led player","Six tracks  ·  Compact controls"]
        for i in 0...2 {
            origin = 26+CGFloat(i)*366
            let x = origin
            text(names[i],x+4,28,20,black,.bold)
            text(captions[i],x+4,51,12.5,color(0x55555a),.medium)
            context.saveGState()
            context.translateBy(x:x,y:76)
            context.saveGState()
            context.setShadow(offset:CGSize(width:0,height:-7),blur:17,color:color(0x161922,0.24).cgColor)
            box(0,0,340,480,18,black)
            context.restoreGState()
            context.saveGState()
            rounded(0,0,340,480,18).addClip()
            switch i { case 0: graphite(); case 1: sleevePlayer(); default: linen() }
            context.restoreGState()
            box(0.5,0.5,339,479,17.5,.clear,i == 2 ? color(0x000000,0.1):color(0xffffff,0.17))
            context.restoreGState()
        }
    }
    func export(_ path:String) throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(bounds.width)*2,pixelsHigh:Int(bounds.height)*2,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:0,bitsPerPixel:0)!
        rep.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep:rep)!.cgContext
        ctx.translateBy(x:0,y:bounds.height)
        ctx.scaleBy(x:1,y:-1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:true)
        draw(bounds)
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path))
    }
}
@MainActor final class Life: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
}
let app = NSApplication.shared
let study = Study(frame:NSMakeRect(0,0,1124,586))
let life = Life()
if CommandLine.arguments.contains("--export") {
    try study.export("Concepts.png")
    if CommandLine.arguments.contains("--check") {
        func tap(_ column: Int, _ x: CGFloat, _ y: CGFloat) {
            study.click(NSPoint(x:26+366*CGFloat(column)+x,y:y+76))
            study.drag = nil
        }
        tap(0,120,263)
        precondition(study.index == 3 && study.position == 0)
        tap(1,170,185)
        precondition(!study.playing)
        tap(2,170,420)
        precondition(study.position == 0.5)
        tap(1,273,24)
        precondition(study.volumePanel == 1)
        try study.export("Check.png")
        precondition(study.actions.allSatisfy { area, _ in
            (0...2).contains { NSMakeRect(26+366*CGFloat($0),76,340,480).contains(area) }
        })
        tap(1,193,24)
        precondition(study.volume == 0.5)
        tap(0,309,379)
        precondition(!study.liked.contains(3))
        tap(2,300,384)
        precondition(study.index == 4 && study.playing)
        print("Interaction checks passed")
    }
} else {
    app.setActivationPolicy(.regular)
    app.delegate = life
    let window = NSWindow(contentRect:study.bounds,styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    window.title = "PicoSpot   ·   Click a song, drag the timeline or try the controls   ·   Silent preview"
    window.contentView = study
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps:true)
    app.run()
}
