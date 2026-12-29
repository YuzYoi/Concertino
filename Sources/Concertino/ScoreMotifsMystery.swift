import SwiftUI

extension ScoreDrawing {
    mutating func fedora() {
        angle = -9
        ink.move(5.8, 19.2)
        ink.to(8.9, 8.2)
        ink.curve(9.8, 5.1, 11, 5.1, 14.3, 6.9)
        ink.curve(18.3, 9.1, 20.5, 3.3, 22.8, 7.6)
        ink.to(26.2, 19.3)
        ink.move(6.1, 17.8)
        ink.curve(-1.1, 18.9, 3, 25.3, 16, 25.3)
        ink.curve(29, 25.3, 33.1, 18.9, 25.9, 17.8)
        trim.move(6.8, 15)
        trim.quad(15, 18.8, 25.2, 15)
        trim.move(5.9, 19)
        trim.quad(15, 23.3, 26.1, 19)
    }
}
