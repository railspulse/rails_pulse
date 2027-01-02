import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import TimeRangeController from '../../../app/javascript/rails_pulse/controllers/time_range_controller'
import { mountController } from '../setup'

const HTML = `
  <div data-controller="time-range" data-time-range-url-value="/time_range">
    <div popover>
      <div role="menu">
        <button data-preset="last_day" data-action="click->time-range#selectPreset">Last Day</button>
        <button data-action="click->time-range#showCustom">Custom</button>
      </div>
    </div>
    <div data-time-range-target="modalWrapper" style="display: none">
      <div data-time-range-target="modal">
        <input data-time-range-target="startInput" type="text" value="" />
        <input data-time-range-target="endInput" type="text" value="" />
        <p data-time-range-target="error" hidden></p>
      </div>
    </div>
  </div>
`

describe('TimeRangeController', () => {
  let app, element, teardown

  beforeEach(async () => {
    // Stub form.submit() to prevent navigation
    vi.spyOn(HTMLFormElement.prototype, 'submit').mockImplementation(() => {})
    // Stub popover API (not implemented in JSDOM)
    HTMLElement.prototype.hidePopover = vi.fn()
    HTMLElement.prototype.showPopover = vi.fn()
    ;({ app, element, teardown } = await mountController('time-range', TimeRangeController, HTML))
  })

  afterEach(() => {
    teardown()
    document.body.style.overflow = ''
    vi.clearAllMocks()
    delete HTMLElement.prototype.hidePopover
    delete HTMLElement.prototype.showPopover
  })

  function ctrl() {
    return app.getControllerForElementAndIdentifier(element, 'time-range')
  }

  function modalWrapper() { return element.querySelector('[data-time-range-target="modalWrapper"]') }
  function startInput() { return element.querySelector('[data-time-range-target="startInput"]') }
  function endInput() { return element.querySelector('[data-time-range-target="endInput"]') }
  function setRange(start, end) {
    startInput().value = start
    endInput().value = end
  }
  function popoverEl() { return element.querySelector('[popover]') }
  function errorMessage() { return element.querySelector('[data-time-range-target="error"]') }

  // # showCustom

  it('shows the modal wrapper', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('flex')
  })

  it('locks body scroll', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    expect(document.body.style.overflow).toBe('hidden')
  })

  it('hides the popover menu', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    expect(popoverEl().hidePopover).toHaveBeenCalledOnce()
  })

  // # closeModal / cancelCustom

  it('closeModal hides the modal wrapper', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    ctrl().closeModal()
    expect(modalWrapper().style.display).toBe('none')
  })

  it('closeModal restores body scroll', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    ctrl().closeModal()
    expect(document.body.style.overflow).toBe('')
  })

  it('cancelCustom clears both inputs', () => {
    setRange('2024-01-01 09:00', '2024-01-31 10:00')
    ctrl().cancelCustom({ preventDefault: vi.fn() })
    expect(startInput().value).toBe('')
    expect(endInput().value).toBe('')
  })

  it('cancelCustom closes the modal', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    ctrl().cancelCustom({ preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('none')
  })

  // # closeOnClickOutside

  it('cancels when click target is the modal wrapper', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    ctrl().closeOnClickOutside({ target: modalWrapper(), preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('none')
  })

  it('does not close when click target is inside the modal', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    ctrl().closeOnClickOutside({ target: startInput(), preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('flex')
  })

  // # applyCustom

  it('closes the modal after applying', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    setRange('2024-01-01 09:00', '2024-01-01 10:00')
    ctrl().applyCustom({ preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('none')
  })

  it('submits the form with start and end times', () => {
    setRange('2024-01-01 09:00', '2024-01-01 10:00')
    ctrl().applyCustom({ preventDefault: vi.fn() })
    expect(HTMLFormElement.prototype.submit).toHaveBeenCalledOnce()
    const form = document.body.querySelector('form[action="/time_range"]')
    expect(form.querySelector('[name="start_time"]').value).toBe('2024-01-01 09:00')
    expect(form.querySelector('[name="end_time"]').value).toBe('2024-01-01 10:00')
  })

  it.each([
    ['both are missing', '', ''],
    ['the start is missing', '', '2024-01-01 10:00'],
    ['the end is missing', '2024-01-01 09:00', '']
  ])('shows a message and does not submit when %s', (_, start, end) => {
    setRange(start, end)
    ctrl().applyCustom({ preventDefault: vi.fn() })
    expect(errorMessage().hidden).toBe(false)
    expect(errorMessage().textContent).toBe('Pick a start and an end.')
    expect(HTMLFormElement.prototype.submit).not.toHaveBeenCalled()
  })

  it.each([
    ['before the start', '2024-01-01 09:00'],
    ['equal to the start', '2024-01-01 10:00']
  ])('shows a message and does not submit when the end is %s', (_, end) => {
    setRange('2024-01-01 10:00', end)
    ctrl().applyCustom({ preventDefault: vi.fn() })
    expect(errorMessage().hidden).toBe(false)
    expect(errorMessage().textContent).toBe('The end must be after the start.')
    expect(HTMLFormElement.prototype.submit).not.toHaveBeenCalled()
  })

  it('hides the message once a range is chosen', () => {
    setRange('', '')
    ctrl().applyCustom({ preventDefault: vi.fn() })
    ctrl().clearError()
    expect(errorMessage().hidden).toBe(true)
  })

  it('closes the open modal on Escape', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    ctrl().closeOnEscape({ preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('none')
  })

  it('leaves the modal open on Escape while the calendar is open', () => {
    ctrl().showCustom({ preventDefault: vi.fn() })
    const calendar = document.createElement('div')
    calendar.className = 'flatpickr-calendar open'
    document.body.appendChild(calendar)
    ctrl().closeOnEscape({ preventDefault: vi.fn() })
    expect(modalWrapper().style.display).toBe('flex')
    calendar.remove()
  })

  it('hides the message again when the modal closes', () => {
    setRange('', '')
    ctrl().applyCustom({ preventDefault: vi.fn() })
    ctrl().closeModal()
    expect(errorMessage().hidden).toBe(true)
  })

  // # selectPreset / submitTimeRange

  it('submits the form with the preset value', () => {
    ctrl().selectPreset({ preventDefault: vi.fn(), currentTarget: element.querySelector('[data-preset="last_day"]') })
    expect(HTMLFormElement.prototype.submit).toHaveBeenCalledOnce()
    const form = document.body.querySelector('form[action="/time_range"]')
    expect(form.querySelector('[name="preset"]').value).toBe('last_day')
  })

  it('includes the _method=patch override in the submitted form', () => {
    ctrl().selectPreset({ preventDefault: vi.fn(), currentTarget: element.querySelector('[data-preset="last_day"]') })
    const form = document.body.querySelector('form[action="/time_range"]')
    expect(form.querySelector('[name="_method"]').value).toBe('patch')
  })
})
