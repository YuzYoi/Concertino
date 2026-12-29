import SwiftUI

extension ScoreDrawing {
    mutating func clue(_ index: Int) {
        switch index {
        case 0: spectacles()
        case 1: bowTie()
        case 2: watch()
        case 3: camera()
        case 4: fedora()
        case 5: magnifier()
        case 6: key()
        case 7: letter()
        case 8: diamond()
        case 9: flashlight()
        case 10: fingerprint()
        default: sneaker()
        }
    }

    private mutating func spectacles() {
        angle = -6
        // Rounded lower rims, flatter brows and a clear arched nose bridge.
        // The open temple ends sit behind the frames, out of the lens area.
        ink.move(2.6, 16.8)
        ink.curve(2.6, 12.8, 5.1, 12.1, 8.4, 12.1)
        ink.curve(12.5, 12.1, 14.3, 13.6, 14, 17.3)
        ink.curve(13.8, 20.7, 12, 23.6, 8.1, 23.6)
        ink.curve(4.7, 23.6, 2.6, 20.7, 2.6, 16.8)
        ink.move(29.4, 16.8)
        ink.curve(29.4, 12.8, 26.9, 12.1, 23.6, 12.1)
        ink.curve(19.5, 12.1, 17.7, 13.6, 18, 17.3)
        ink.curve(18.2, 20.7, 20, 23.6, 23.9, 23.6)
        ink.curve(27.3, 23.6, 29.4, 20.7, 29.4, 16.8)
        ink.move(14.2, 16.5)
        ink.quad(16, 14.7, 17.8, 16.5)
        trim.move(2.8, 14.8)
        trim.to(6, 8.4)
        trim.quad(7.3, 5.9, 10, 7.4)
        trim.move(29.2, 14.8)
        trim.to(26, 8.4)
        trim.quad(24.7, 5.9, 22, 7.4)
        if !small {
            trim.line(6.1, 17.7, 8.5, 15.4)
            trim.line(21.5, 17.7, 23.9, 15.4)
        }
    }

    private mutating func bowTie() {
        angle = -7
        ink.move(13, 13.1)
        ink.curve(8.8, 10.8, 3.6, 4.8, 2.8, 11.1)
        ink.quad(2.2, 16, 2.9, 21.3)
        ink.curve(3.8, 27.8, 10.4, 20.5, 13, 18.9)
        ink.move(19, 13)
        ink.curve(22.5, 11.1, 28.3, 4.1, 29.1, 10.6)
        ink.quad(29.8, 16.2, 29.1, 21.5)
        ink.curve(28.2, 27.5, 22.6, 21, 19, 19)
        trim.box(12.8, 12, 6.4, 8, 2.3)
        if !small {
            detail.move(7.5, 14.4)
            detail.quad(10.1, 14.7, 12.6, 16.4)
            detail.move(19.4, 15.7)
            detail.quad(22, 17.3, 24.5, 17.4)
        }
        if large {
            detail.move(4, 23.3)
            detail.quad(4.7, 20.7, 8.1, 19.1)
            detail.move(28.1, 8.8)
            detail.quad(27, 11.6, 23.9, 12.7)
        }
    }

    private mutating func watch() {
        angle = 10
        ink.ring(16, 16, 9.5)
        ink.move(9.4, 9)
        ink.to(10.2, 4)
        ink.quad(10.5, 2.3, 12.2, 2.3)
        ink.to(19.8, 2.3)
        ink.quad(21.5, 2.3, 21.8, 4)
        ink.to(22.6, 9)
        ink.move(9.4, 23)
        ink.to(10.2, 28)
        ink.quad(10.5, 29.7, 12.2, 29.7)
        ink.to(19.8, 29.7)
        ink.quad(21.5, 29.7, 21.8, 28)
        ink.to(22.6, 23)
        trim.line(12.2, 14, 16, 16)
        trim.to(19.9, 11.3)
        trim.line(27.2, 14.4, 27.2, 17.6)
        detail.line(25.5, 16, 27, 16)
        if !small { detail.line(16, 21.4, 16, 22.5) }
        if !compact {
            detail.line(9.5, 16, 10.6, 16)
            detail.line(21.4, 16, 22.5, 16)
            detail.line(16, 9.5, 16, 10.6)
        }
        if large { detail.line(16, 16, 18.4, 20.5) }
    }

    private mutating func camera() {
        angle = -6
        ink.move(5.3, 8.3)
        ink.to(10, 8.3)
        ink.to(11.9, 5.6)
        ink.quad(12.7, 4.4, 14.2, 4.4)
        ink.to(18.5, 4.4)
        ink.quad(20, 4.4, 20.7, 5.6)
        ink.to(22.4, 8.3)
        ink.to(26.7, 8.3)
        ink.quad(29.3, 8.3, 29.3, 11.1)
        ink.to(29.3, 23.8)
        ink.quad(29.3, 26.6, 26.7, 26.6)
        ink.to(5.3, 26.6)
        ink.quad(2.7, 26.6, 2.7, 23.8)
        ink.to(2.7, 11.1)
        ink.quad(2.7, 8.3, 5.3, 8.3)
        trim.ring(16.3, 17.2, 5.8)
        trim.line(23.8, 12, 25.5, 12)
        if !compact {
            ink.line(5.4, 5.9, 8.2, 5.9)
            trim.move(13.9, 17.2)
            trim.quad(14, 15.2, 16, 14.9)
            detail.line(3.1, 14.9, 7.4, 14.9)
            detail.line(25.4, 14.9, 28.8, 14.9)
        }
    }

    private mutating func fedora() {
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
        if !small {
            detail.move(11.4, 9.7)
            detail.quad(13, 11.2, 16.3, 11.1)
        }
    }

    private mutating func magnifier() {
        ink.ring(12.3, 12.4, 9.8)
        trim.line(19.6, 19.7, 21.7, 21.8)
        trim.move(23.4, 19.8)
        trim.to(29, 25.4)
        trim.curve(31.5, 27.9, 27.8, 31.5, 25.3, 29)
        trim.to(19.7, 23.4)
        trim.close()
        trim.move(6.7, 12.3)
        trim.quad(7.2, 7.6, 11.7, 6.9)
        if large {
            detail.move(18, 12.4)
            detail.quad(17.7, 15.6, 15.3, 17)
        }
    }

    private mutating func key() {
        angle = 45
        ink.move(13.3, 13.6)
        ink.curve(5.8, 10.4, 7.6, -0.1, 16, -0.1)
        ink.curve(24.4, -0.1, 26.2, 10.4, 18.7, 13.6)
        ink.to(18.7, 20.6)
        ink.to(23.2, 20.6)
        ink.to(23.2, 23.9)
        ink.to(20.3, 23.9)
        ink.to(20.3, 27)
        ink.to(22.2, 27)
        ink.to(22.2, 29.7)
        ink.to(13.3, 29.7)
        ink.close()
        trim.ring(16, 6.3, 2.7)
        trim.line(12.1, 16.9, 19.9, 16.9)
        if large { detail.line(15.7, 20.4, 15.7, 27.8) }
    }

    private mutating func letter() {
        angle = -8
        ink.box(2.8, 6, 26.4, 20, 2.9)
        ink.line(4, 7.8, 12.8, 15.2)
        ink.line(28, 7.8, 19.2, 15.2)
        ink.line(4, 24.6, 10.6, 18.7)
        ink.line(28, 24.6, 21.4, 18.7)
        trim.ring(16, 17, 3.9)
        if !small {
            trim.line(14.8, 20.9, 13.6, 23.1)
            trim.line(17.2, 20.9, 18.4, 23.1)
        }
        if large { detail.line(13.4, 9.7, 18.6, 9.7) }
    }

    private mutating func diamond() {
        angle = 7
        ink.move(2.2, 13.1)
        ink.to(8.1, 5.1)
        ink.to(23.9, 5.1)
        ink.to(29.8, 13.1)
        ink.to(16, 27.9)
        ink.close()
        trim.line(2.6, 13.1, 29.4, 13.1)
        trim.move(10.4, 13.1)
        trim.to(16, 27.6)
        trim.to(21.6, 13.1)
        if !compact {
            detail.line(8.1, 5.3, 10.4, 13.1)
            detail.to(16, 5.3)
            detail.to(21.6, 13.1)
            detail.to(23.9, 5.3)
        }
    }

    private mutating func flashlight() {
        angle = 43
        ink.move(7.8, 6.5)
        ink.to(24.2, 6.5)
        ink.to(24.2, 10)
        ink.quad(24.2, 12.4, 20.4, 15.9)
        ink.to(20.4, 30.1)
        ink.quad(20.4, 32.4, 18.1, 32.4)
        ink.to(13.9, 32.4)
        ink.quad(11.6, 32.4, 11.6, 30.1)
        ink.to(11.6, 15.9)
        ink.quad(7.8, 12.4, 7.8, 10)
        ink.close()
        trim.line(16, 2, 16, -2.2)
        trim.line(11.9, 3.5, 10.9, 1.6)
        trim.line(20.1, 3.5, 21.1, 1.6)
        trim.line(11.8, 16, 20.2, 16)
        trim.line(16, 20.6, 16, 23.7)
        if !compact {
            detail.line(8.1, 10, 23.9, 10)
            detail.line(11.9, 28.5, 20.1, 28.5)
        }
    }

    private mutating func fingerprint() {
        angle = 16
        ink.move(4.1, 15)
        ink.curve(3.4, -1.5, 27.7, -2.3, 27.7, 13.7)
        ink.quad(27.6, 18.3, 25.9, 22.9)
        ink.move(7.3, 21.9)
        ink.curve(10.2, 17.8, 6.1, 6.8, 16, 6.8)
        ink.curve(22.7, 6.8, 24.1, 13.1, 22.2, 20.9)
        trim.move(10.9, 25.4)
        trim.curve(14.9, 19.3, 10, 11.2, 16, 11.2)
        trim.curve(20.7, 11.2, 18.8, 23.9, 16, 28.9)
        if !small {
            ink.move(15.8, 15.6)
            ink.quad(16.3, 21.6, 13.7, 25.6)
            ink.move(4.2, 18.6)
            ink.to(3.1, 21.7)
            trim.move(21.1, 24.6)
            trim.quad(20.6, 26.5, 19.5, 28.3)
        }
    }

    private mutating func sneaker() {
        // The upturned toe, notched collar and heel cushion read as a
        // trainer even when the miniature drops the seams and motion marks.
        angle = -12
        ink.move(3.6, 19.7)
        ink.quad(2.9, 15.9, 4.6, 10.7)
        ink.quad(5.1, 9, 6.9, 10.8)
        ink.curve(9.2, 13.2, 12.3, 12.8, 13.7, 9.5)
        ink.quad(14.7, 7, 16.6, 9.2)
        ink.curve(19.6, 13.1, 21.7, 15.6, 26.4, 16.5)
        ink.quad(29.3, 17.1, 29.5, 20.3)
        trim.move(3.6, 19.6)
        trim.curve(12.2, 18.5, 21, 23.9, 29.5, 20.3)
        trim.curve(29.3, 25.1, 21.4, 26.7, 13.8, 24.4)
        trim.curve(7.8, 22.7, 3.2, 26.4, 3.6, 19.6)
        trim.line(17.2, 10.2, 14.5, 13.5)
        trim.line(20.6, 13.4, 17.9, 16.5)
        if !compact {
            detail.move(4.5, 14.9)
            detail.quad(8.2, 14.9, 9.8, 19.6)
            detail.move(23.7, 16.1)
            detail.quad(21.7, 17.8, 21.9, 21.1)
        }
        if large {
            trim.line(7.4, 7, 3.3, 6.9)
            trim.line(10.3, 4, 7.9, 4)
        }
    }
}
