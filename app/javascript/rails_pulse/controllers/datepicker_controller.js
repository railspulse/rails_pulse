// Started from css-zero 1.1.5 (https://github.com/lazaronixon/css-zero) and
// maintained here as part of Rails Pulse.
// Copyright (c) 2024 Nixon (Lázaro Nixon). Released under the MIT License;
// full text in app/assets/stylesheets/rails_pulse/foundation/CSS-ZERO-LICENSE.txt

import { Controller } from "@hotwired/stimulus"
import flatpickr from "flatpickr"

export default class extends Controller {
  static targets = [ "details" ]
  static values  = {
    type: String, disable: Array,
    mode: { type: String, default: "single" },
    showMonths: { type: Number, default: 1 },
    dateFormat: { type: String, default: "F d, Y" },
    dateTimeFormat: { type: String, default: "M d, Y h:i K" }
  }

  connect() {
    if (this.typeValue == "time") {
      this.flatpickr = flatpickr(this.element, this.#timeOptions)
    } else if (this.typeValue == "datetime") {
      this.flatpickr = flatpickr(this.element, this.#dateTimeOptions)
    } else {
      this.flatpickr = flatpickr(this.element, this.#basicOptions)
    }
  }

  disconnect() {
    this.flatpickr.destroy()
  }

  get #timeOptions() {
    return { dateFormat: "H:i", enableTime: true, noCalendar: true }
  }

  get #dateTimeOptions() {
    return { ...this.#baseOptions, altFormat: this.dateTimeFormatValue, dateFormat: "Y-m-d H:i", enableTime: true }
  }

  get #basicOptions() {
    return { ...this.#baseOptions, altFormat: this.dateFormatValue, dateFormat: "Y-m-d" }
  }

  get #baseOptions() {
    return {
      altInput: true,
      disable: this.disableValue,
      mode: this.modeValue,
      showMonths: this.#monthsThatFit
    }
  }

  // Each month is about 220px wide, so two side by side do not fit a phone.
  get #monthsThatFit() {
    return window.matchMedia("(max-width: 40rem)").matches ? 1 : this.showMonthsValue
  }
}
