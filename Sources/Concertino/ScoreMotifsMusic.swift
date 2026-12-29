import SwiftUI

extension ScoreDrawing {
    mutating func instrument(_ index: Int) {
        switch index {
        case 0: violin()
        case 1: piano()
        case 2: trumpet()
        case 3: drum()
        case 4: harp()
        case 5: saxophone()
        case 6: guitar()
        case 7: horn()
        case 8: maracas()
        case 9: pipes()
        case 10: bell()
        default: triangle()
        }
    }

    private mutating func violin() {
        angle = 37
        let neck: CGFloat = small ? 16 : 14.6
        // Shoulder, inward C-bout, then the wider lower bout.
        ink.move(neck, 9.5)
        ink.curve(10.5, 9.7, 9, 12.3, 9.6, 15.1)
        ink.curve(13, 15.1, 12.1, 20.8, 8.3, 19.9)
        ink.curve(4.9, 25.2, 8.5, 30.5, 16, 30.5)
        ink.curve(23.5, 30.5, 27.1, 25.2, 23.7, 19.9)
        ink.curve(19.9, 20.8, 19, 15.1, 22.4, 15.1)
        ink.curve(23, 12.3, 21.5, 9.7, 32 - neck, 9.5)
        if small {
            trim.line(16, 1.1, 16, 19)
            trim.line(13.4, 4.4, 18.6, 4.4)
        } else {
            trim.oval(16, 1.7, 1.8, 2.1)
            trim.line(14.8, 3.5, 14.3, 16.7)
            trim.to(17.7, 16.7)
            trim.to(17.2, 3.5)
            trim.line(12.8, 5, 14.5, 5)
            trim.line(17.5, 6.5, 19.2, 6.5)
        }
        if compact {
            trim.line(13.7, 23, 18.3, 23)
            trim.line(16, 23, 16, 30)
        } else {
            trim.line(14.4, 24.9, 17.6, 24.9)
            trim.quad(16, 28.8, 16, 30.3)
            trim.quad(16, 28.8, 14.4, 24.9)
            detail.line(16, 17.1, 16, 24.7)
            for s: CGFloat in [-1, 1] {
                detail.move(16 + 2.2 * s, 19)
                detail.curve(16 + 3.8 * s, 18.7, 16 + 2.2 * s, 24.6, 16 + 4.7 * s, 23.6)
            }
            if large { detail.line(14.6, 21.5, 17.4, 21.5) }
        }
    }

    private mutating func piano() {
        angle = -6
        ink.move(3.5, 24.8)
        ink.to(3.5, 10.1)
        ink.curve(3.5, 2.2, 13.4, 0.1, 16.6, 6.4)
        ink.curve(20.8, 14.3, 28.5, 8.2, 28.5, 16.2)
        ink.to(28.5, 24.8)
        ink.quad(28.5, 27.4, 26, 27.4)
        ink.to(6, 27.4)
        ink.quad(3.5, 27.4, 3.5, 24.8)
        ink.close()
        ink.line(3.6, 17.2, 28.4, 17.2)
        // Keep the missing accidental between E and F. A larger keyboard
        // includes the full octave and the second group of three black keys.
        let count = compact ? 5 : 7
        for i in 1..<count {
            let x = 3.5 + CGFloat(i) * 25 / CGFloat(count)
            if i != 3 {
                trim.line(x, 17.5, x, 22.1)
                if !compact { detail.line(x + 0.75, 17.4, x + 0.75, 22) }
            }
            detail.line(x, i == 3 ? 17.8 : 22.5, x, 27.1)
        }
        if !small {
            detail.move(6.7, 12.3)
            detail.curve(6.5, 6.5, 10.8, 4.4, 13.6, 7.3)
        }
        if large { detail.line(6.6, 14.8, 24.9, 14.8) }
    }

    private mutating func trumpet() {
        angle = -25
        ink.line(2.6, 12.5, 2.6, 16.5)
        ink.line(2.6, 14.5, 6, 14.5)
        ink.line(6, 12.7, 15.6, 12.7)
        ink.curve(21, 12.7, 25.8, 10, 27.2, 6.3)
        if compact { ink.to(27.2, 22.7) }
        else {
            ink.curve(30.5, 4.9, 30.5, 24.1, 27.2, 22.7)
            detail.move(27.2, 6.3)
            detail.curve(24.8, 7.7, 24.8, 21.3, 27.2, 22.7)
        }
        ink.curve(25.4, 19, 21, 16.3, 15.6, 16.3)
        ink.to(6, 16.3)
        ink.close()
        ink.move(10, 16.3)
        ink.curve(4.8, 16.3, 4.8, 23.6, 10, 23.6)
        ink.to(16.2, 23.6)
        ink.curve(21.6, 23.6, 21.6, 16.3, 16.2, 16.3)
        for x: CGFloat in [8.6, 13, 17.4] {
            trim.line(x, 9, x, 12.5)
            if !compact {
                trim.line(x - 1, 9, x + 1, 9)
                detail.line(x, 16.6, x, 20.2)
            }
        }
    }

    private mutating func drum() {
        angle = 8
        ink.oval(16, 12.7, 12.4, 4.45)
        ink.move(3.6, 12.7)
        ink.to(3.6, 23)
        ink.curve(3.6, 29.3, 28.4, 29.3, 28.4, 23)
        ink.to(28.4, 12.7)
        trim.move(6.2, 15.8)
        trim.to(10, 24.7)
        trim.to(16, 17.4)
        trim.to(22, 24.7)
        trim.to(25.8, 15.8)
        trim.line(4.3, 4.1, 13.5, 12.9)
        trim.line(23.4, 2.3, 18.8, 12.5)
        if !compact {
            trim.ring(13.5, 12.9, 0.72)
            trim.ring(18.8, 12.5, 0.72)
            detail.move(3.7, 20.9)
            detail.curve(4.7, 26.7, 27.3, 26.7, 28.3, 20.9)
        }
    }

    private mutating func harp() {
        angle = 5
        // The neck rolls over into the column. The strings terminate at
        // different heights along the sloping soundboard.
        ink.move(5.1, 10.7)
        ink.curve(1.3, 3.6, 6, 1, 11, 5.1)
        ink.curve(18.9, 11.4, 19, 2.9, 24.7, 3.1)
        ink.curve(29, 3.3, 28.9, 7.4, 26.4, 9)
        ink.to(26.4, 26)
        ink.quad(26.4, 28.6, 24, 28.6)
        ink.to(18.7, 28.6)
        ink.curve(14.8, 26.8, 7.6, 15.8, 5.1, 10.7)
        if compact {
            trim.line(10.5, 5.4, 10.5, 19.5)
            trim.line(15.8, 7.4, 15.8, 25.5)
            trim.line(21.1, 4.6, 21.1, 28)
        } else {
            trim.line(22.4, 9, 22.4, 27.9)
            detail.line(21.4, 8.8, 26.1, 8.8)
            detail.line(9.8, 6, 9.8, 14.3)
            detail.line(13, 8.1, 13, 18.7)
            detail.line(16.2, 8.9, 16.2, 22.6)
            detail.line(19.4, 7.7, 19.4, 25.9)
            trim.move(5, 6.5)
            trim.curve(9.1, 13, 15.7, 25.4, 22.1, 27.6)
            if large { detail.ring(24.5, 6, 0.75) }
        }
    }

    private mutating func saxophone() {
        angle = 17
        ink.move(2.2, 9.5)
        ink.curve(5.7, 7.6, 7.6, 2.9, 10.8, 2.9)
        ink.curve(16, 2.9, 14.5, 10.1, 14.5, 21.3)
        ink.curve(14.5, 25.6, 21.2, 25.2, 20.7, 20.9)
        ink.quad(20.5, 16.9, 17.7, 13.8)
        ink.move(28.7, 13.6)
        ink.quad(26.4, 17.2, 26.4, 20.7)
        ink.curve(26.4, 32.8, 8.1, 32.8, 8.1, 21.2)
        ink.to(10.1, 7.6)
        ink.curve(10.4, 5, 7.4, 10.4, 3.5, 11.4)
        ink.to(2.2, 9.5)
        trim.oval(23.2, 12.8, 5.7, 2.35)
        for y: CGFloat in [13.1, 17.4, 21.7] {
            let x = (21.7 - y) * 0.14 + 8.1
            trim.line(x - 2, y - 0.5, x, y)
            if !compact { detail.ring(x - 2.2, y - 0.5, 0.68) }
        }
        if !compact {
            detail.move(12.2, 24.9)
            detail.quad(15.2, 28, 19.3, 26.6)
        }
    }

    private mutating func guitar() {
        angle = 43
        // A longer neck and a smaller upper bout distinguish the acoustic
        // guitar from the violin even without frets or tuning pegs.
        ink.move(14, 12)
        ink.curve(9.8, 11, 8.1, 15.1, 9.7, 18.3)
        ink.curve(11.4, 21.6, 7.3, 21.7, 7.4, 25.6)
        ink.curve(7.4, 32.8, 24.6, 32.8, 24.6, 25.6)
        ink.curve(24.6, 21.7, 20.6, 21.6, 22.3, 18.3)
        ink.curve(23.9, 15.1, 22.2, 11, 18, 12)
        ink.to(17.5, 4.4)
        ink.quad(18.8, 2.1, 18.4, -0.8)
        ink.quad(16, -1.8, 13.6, -0.8)
        ink.quad(13.2, 2.1, 14.5, 4.4)
        ink.close()
        trim.ring(16, 20.2, compact ? 3.5 : 3)
        trim.line(12.3, 26.6, 19.7, 26.6)
        if compact {
            detail.line(16, 12.6, 16, 16.7)
            detail.line(16, 23.7, 16, 26.6)
        } else {
            for y: CGFloat in [4.4, 7.5, 10.4] {
                detail.line(14.4, y, 17.6, y)
            }
            detail.line(14, 12, 13.8, 17.9)
            detail.line(18, 12, 18.2, 17.9)
            for x: CGFloat in [15, 17] {
                detail.line(x, large ? 13.3 : 23.1, x, 26.6)
            }
        }
        let pegs: [CGFloat] = large ? [0.1, 1.9, 3.6] : (small ? [1.6] : [0.5, 3])
        for y in pegs {
            detail.line(12, y, 13.7, y)
            detail.line(18.3, y, 20, y)
        }
    }

    private mutating func horn() {
        angle = -5
        ink.move(20.1, 3.8)
        ink.curve(21, 9.7, 17.2, 9.9, 11.8, 10.3)
        ink.curve(6.5, 10.7, 2.8, 14.8, 2.8, 19.9)
        ink.curve(2.8, 31.8, 20.2, 32.5, 21.5, 20)
        ink.curve(21.9, 15.2, 24.6, 14, 29.3, 15.3)
        if compact {
            ink.to(20.1, 3.8)
        } else {
            ink.curve(25.9, 15.2, 18.9, 5.9, 20.1, 3.8)
            ink.curve(22.8, 1.8, 31.6, 13.4, 29.3, 15.3)
        }
        trim.move(3.1, 3.3)
        trim.to(3.5, 7.7)
        trim.quad(5.8, 7.5, 6.6, 5.3)
        trim.quad(5.3, 3.3, 3.1, 3.3)
        trim.move(6.6, 5.3)
        trim.curve(10.2, 5.8, 8.4, 12.9, 14.5, 14.7)
        trim.curve(21, 16.5, 17.8, 26.9, 11, 25.5)
        trim.curve(4.3, 24.1, 5.3, 13.4, 14.5, 14.7)
        if !compact {
            for x: CGFloat in [11.5, 14.2, 16.9] {
                detail.line(x, 7, x + 0.7, 10)
                detail.line(x - 0.6, 7, x + 0.6, 7)
            }
        }
        if large {
            detail.move(8.5, 16.2)
            detail.to(10, 20.1)
            detail.curve(10.5, 21.6, 12.9, 20.5, 12.4, 19.1)
            detail.to(10.7, 14.7)
            detail.move(12.4, 19.1)
            detail.curve(13, 20.5, 15.3, 19.4, 14.8, 18)
            detail.to(13.2, 14.6)
        }
    }

    private mutating func maracas() {
        angle = -5
        ink.move(8.7, 17.2)
        ink.curve(3.1, 15.3, 0.1, 7.2, 5, 4.3)
        ink.curve(10.1, 1.4, 14.7, 8.3, 14, 13.4)
        ink.curve(13.6, 16.7, 11.3, 18.1, 8.7, 17.2)
        ink.close()
        ink.move(18, 12.9)
        ink.curve(17.4, 7.5, 22.2, 0.7, 27, 3.7)
        ink.curve(31.8, 6.7, 28.9, 14.9, 23.3, 16.8)
        ink.curve(20.1, 17.9, 18.3, 16.1, 18, 12.9)
        ink.close()
        trim.move(3.7, 12.1)
        trim.quad(8.7, 11.7, 12.3, 7.2)
        trim.move(19.7, 6.7)
        trim.quad(23, 11, 28.5, 11.6)
        if small {
            trim.line(10.9, 17.4, 20.8, 29)
            trim.line(21.2, 17, 11.2, 29)
        } else {
            // The second handle passes behind the first.
            trim.move(9.6, 17.5)
            trim.curve(15.7, 23, 17, 26.6, 19.3, 29)
            trim.curve(21, 31.1, 23.8, 28.4, 21.7, 26.6)
            trim.quad(15.4, 21.2, 12.5, 16.6)
            trim.line(19.4, 16.2, 16, 21.0)
            trim.line(22.4, 17, 17.7, 23)
            trim.move(14.7, 22.8)
            trim.to(10.1, 27.3)
            trim.curve(8.5, 29.1, 11.2, 31, 12.5, 29.2)
            trim.to(16.1, 24.7)
        }
        if !compact {
            detail.move(5.7, 15)
            detail.quad(10.5, 14.4, 13.8, 10.4)
            detail.move(18.4, 9.9)
            detail.quad(21.7, 13.8, 26.6, 14.4)
        }
    }

    private mutating func pipes() {
        angle = 10
        let count = small ? 4 : 5
        let step = 24.4 / CGFloat(count)
        let start: CGFloat = compact ? 10 : 13.2
        if compact {
            ink.line(3.8, 5, 28.2, 5)
            trim.line(2.8, 10, 29.2, 10)
        } else {
            trim.box(2.8, 10, 26.4, 3.2, 1.2)
        }
        for i in 0..<count {
            let x = 28.2 - CGFloat(i) * step
            let y = 17 + CGFloat(i) * (12 / CGFloat(count - 1))
            if !compact { trim.oval(x - step / 2, 5, step / 2, 1.4) }
            ink.line(x, 5, x, 10)
            ink.move(x, start)
            ink.to(x, y - 1.8)
            ink.curve(x, y + 0.6, x - step, y + 0.6, x - step, y - 1.8)
        }
        ink.line(3.8, 5, 3.8, 10)
        ink.line(3.8, start, 3.8, 27.2)
    }

    private mutating func bell() {
        angle = 17
        ink.move(3.8, 23.3)
        ink.curve(11.4, 16.9, 5.5, 7.7, 16, 7.7)
        ink.curve(26.5, 7.7, 20.6, 16.9, 28.2, 23.3)
        trim.oval(16, 4.8, 2.4, 2.9)
        ink.curve(28.2, 19.1, 3.8, 19.1, 3.8, 23.3)
        ink.quad(3.8, 26.2, 14.6, 26.5)
        ink.move(28.2, 23.3)
        ink.quad(28.2, 25.8, 19.9, 26.4)
        trim.ring(17.3, 27, 2.7)
        if !compact { detail.line(16, 20.2, 17, 24.3) }
        trim.move(4.9, 16.1)
        trim.quad(3.1, 14.6, 3, 11.8)
        trim.move(27.1, 16.1)
        trim.quad(28.9, 14.6, 29, 11.8)
        if !small {
            detail.move(12, 16.5)
            detail.quad(12.3, 11.9, 15.1, 11.3)
        }
    }

    private mutating func triangle() {
        angle = -8
        ink.move(21.7, 16)
        ink.to(17.6, 7.8)
        ink.quad(15.7, 4.2, 13.8, 7.8)
        ink.to(3, 25.1)
        ink.quad(1.4, 28.4, 5.6, 28.4)
        ink.to(25.7, 28.4)
        ink.quad(29.8, 28.4, 28.3, 25.2)
        ink.to(26.6, 22.2)
        if compact {
            trim.ring(15.7, 3.9, 2.1)
            trim.line(14.7, 24, 29.5, 13.8)
        } else {
            trim.move(15.7, 6)
            trim.curve(10.8, -0.1, 22.8, 0.6, 15.7, 6)
            trim.line(15.5, 24, 22.9, 18.9)
            trim.move(23.4, 17)
            trim.to(28.5, 13.4)
            trim.curve(30, 12.3, 31.4, 14.6, 29.9, 15.6)
            trim.to(24.9, 19.1)
            trim.curve(23.3, 20.2, 21.9, 18.1, 23.4, 17)
        }
    }
}
