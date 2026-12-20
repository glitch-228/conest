import 'package:flutter/widgets.dart';

/// Whether this subtree's local route and every containing navigator route are
/// current. A nested navigator may otherwise stay current under a root dialog.
/// Call while mounted; this says nothing about app lifecycle or geometry.
bool allContainingRoutesCurrent(BuildContext context) {
  if (ModalRoute.isCurrentOf(context) != true) return false;
  var current = true;
  context.visitAncestorElements((element) {
    if (element.widget is Navigator) {
      if (ModalRoute.isCurrentOf(element) == false) {
        current = false;
        return false;
      }
    }
    return true;
  });
  return current;
}
