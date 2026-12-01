/// The instant the home-screen widget and the car UI count down to for a parked session.
///
/// A paid meter or ParkNYC session ends at `paidUntil`, but a street-cleaning or no-parking window can start EARLIER
/// ("paid until 6 PM" on a block that turns No Standing at 4 PM). The deadline the driver must obey is the earlier one,
/// so the countdown never shows a later time than the verdict's own move-by. Either input may be null.
DateTime? sessionDeadline({DateTime? paidUntil, DateTime? moveByInstant}) {
  if (paidUntil == null) return moveByInstant;
  if (moveByInstant == null) return paidUntil;
  return paidUntil.isBefore(moveByInstant) ? paidUntil : moveByInstant;
}
