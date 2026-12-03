// Started from css-zero 1.1.5 (https://github.com/lazaronixon/css-zero) and
// maintained here as part of Rails Pulse.
// Copyright (c) 2024 Nixon (Lázaro Nixon). Released under the MIT License;
// full text in app/assets/stylesheets/rails_pulse/foundation/CSS-ZERO-LICENSE.txt

import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [ "menu" ]

  show() {
    this.menuTarget.show()
  }

  showModal() {
    this.menuTarget.showModal()
  }

  close() {
    this.menuTarget.close()
  }

  closeOnClickOutside({ target }) {
    target.nodeName === "DIALOG" && this.close()
  }
}
