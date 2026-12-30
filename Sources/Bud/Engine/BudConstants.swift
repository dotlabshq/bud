import Foundation

/// Tasarımın bütün sabitleri. Kaynak: design/reference/reference.html (`K`) ve design/SPEC.md.
/// Değerleri "iyileştirme" ya da yuvarlama; golden.json testleri bunlara bağlı.
/// Ölçüler 60 pt yüksekliğindeki referans Dock uzayındadır, y aşağı doğru artar.
enum K {
    // Yerleşim
    static let D = 290.0            // Dock camının sağ kenarı
    static let CY = 132.0           // Dock camının dikey ortası
    static let dockH = 60.0
    static let dockRadius = 19.0
    static let left = 30.0
    static let gap = 16.0
    static let dropH = 44.0
    static let dropW = 44.0
    static let openW = 178.0
    static let askW = 170.0
    static let codexOpenW = 104.0
    static let maxTextW = 320.0     // yazı sığmıyorsa damlanın en geniş hali
    static let idleX = -26.0
    static let idleMain = 40.0
    static let idleSub = 16.0
    static let subW = 18.0
    static let subDX = 22.0
    static let subDX2 = 24.0
    static let subDY = [-11.0, 13.0, -2.0]
    static let maxX = 374.0

    // Hareket
    static let tickHz = 60.0
    static let maxFrameTime = 0.1
    static let stiff = 0.055
    static let damp = 0.79
    static let levelEase = 0.1
    static let stretchK = 0.9
    static let stretchMax = 10.0
    static let squash = 0.7
    static let restEpsilon = 0.01

    // Sıvı
    static let inset = 7.0
    static let waveA = 1.6
    static let waveK = 0.16
    static let waveW = 3.2
    static let slosh = 0.5
    static let liquidHiddenAbove = 70.0

    // Cam birleşmesi
    static let blurSigma = 7.0
    static let threshold = 10.5 / 22    // alfa' = 22·alfa − 10 eğrisinin orta noktası

    /// Köprü Dock'un içine bu kadar girer; Dock'un kendi kenar çizgisi köprünün altında kalır.
    static let dockOverlap = 2.0

    // Yazı ve düğmeler
    static let textDelay = 0.2
    static let textFade = 0.2
    static let fontSize = 12.0
    static let textPadding = 18.0
    static let checkSize = 20.0
    static let buttonSize = 28.0
    static let buttonGap = 6.0
    static let buttonIcon = 15.0
    static let textToButton = 10.0
    static let requestPadding = 20.0
    /// Tasarımda 320; komutun tamamı okunabilsin diye izin isteği yer varsa buna kadar genişler.
    static let maxRequestW = 420.0
    /// Damla yeni açılırken ya da istek değişirken yapılan tıklama onay sayılmaz.
    static let buttonGuard = 0.7

    // Zaman
    static let doneSeconds = 1.7

    // Üzerine gelme alanı
    static let hoverIdle = (from: -8.0, to: 18.0)
    static let hoverFrom = 10.0
    static let hoverOver = 4.0

    // Köşe yerleşimi (Dock'un yanında yer yokken): ekranın alt kenarı ve damlanın sağ sınırı
    static let cornerEdgeY = CY + dockH / 2
    static let cornerRight = D + maxX
    /// Alt kenardan uzaklık. 14 + 44 < 60: damla burada da Dock'un üst çizgisini aşmaz.
    static let cornerGap = 14.0
}
