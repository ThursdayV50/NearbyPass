import Foundation

@main
struct ClassicPresenceTests {
    static func main() {
        var phone = ClassicObservation()
        for time in [10.0, 40, 70] { phone.completeWithoutResponse(at: time) }
        precondition(phone.state(at: 72) == .pending)
        phone.receive(at: 80)
        precondition(phone.state(at: 110) == .reachable && phone.state(at: 126) == .pending)
        phone.completeWithoutResponse(at: 115)
        precondition(phone.state(at: 116) == .pending)
        phone.completeWithoutResponse(at: 145)
        phone.interrupt()
        phone.completeWithoutResponse(at: 175)
        phone.completeWithoutResponse(at: 205)
        precondition(phone.state(at: 205) == .pending)
        phone.completeWithoutResponse(at: 235)
        precondition(phone.state(at: 236) == .missing && phone.state(at: 296) == .pending)
        phone.completeWithoutResponse(at: 310)
        precondition(phone.state(at: 310) == .pending)
        phone.receive(at: 312)
        precondition(phone.state(at: 313) == .reachable)
        print("经典蓝牙在场测试通过")
    }
}
