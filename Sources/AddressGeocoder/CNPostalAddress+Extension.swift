//
//  CNPostalAddress+Extension.swift
//  AddressGeocoder
//

import Contacts

extension CNPostalAddress {
    /// The address as mailing-address text, which is what the providers are asked to look up.
    public var addressString: String {
        CNPostalAddressFormatter.string(from: self, style: .mailingAddress)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
