import SwiftUI

extension ScoreDrawing {
    mutating func violin() {
        angle = 37
        // Shoulder, inward C-bout, then the wider lower bout.
        ink.move(16, 9.5)
        ink.curve(10.5, 9.7, 9, 12.3, 9.6, 15.1)
        ink.curve(13, 15.1, 12.1, 20.8, 8.3, 19.9)
        ink.curve(4.9, 25.2, 8.5, 30.5, 16, 30.5)
        ink.curve(23.5, 30.5, 27.1, 25.2, 23.7, 19.9)
        ink.curve(19.9, 20.8, 19, 15.1, 22.4, 15.1)
        ink.curve(23, 12.3, 21.5, 9.7, 16, 9.5)
        trim.ring(16, 0.4, 1)
        trim.line(16, 1.4, 16, 17.8)
        trim.line(13.7, 3.5, 16, 3.5)
        trim.line(16, 6.1, 18.3, 6.1)
        trim.line(14, 24.2, 18, 24.2)
        trim.line(16, 24.2, 16, 30.2)
    }
}
