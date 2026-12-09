using System;
using System.Globalization;
using Microsoft.Xrm.Sdk;
using Microsoft.Xrm.Sdk.Query;

namespace OpenTavu.Dataverse.Common
{
    /// <summary>
    /// Helpers for the result text a plugin returns to the user (for example the daily jobs' Summary output): the
    /// caller's UI language and a count with a noun that agrees with it.
    /// </summary>
    internal static class SummaryText
    {
        /// <summary>English (LCID 1033), the default.</summary>
        internal const int English = 1033;

        /// <summary>Spanish (LCID 3082), the other UI language OpenTavu ships.</summary>
        internal const int Spanish = 3082;

        /// <summary>
        /// The UI language of the user <paramref name="userId"/> from usersettings.uilanguageid: 3082 when it is 3082,
        /// else 1033 (no row, no value, 0 or any other language). Read with the system service: a caller such as the
        /// gateway's application user is not given read on user settings.
        /// </summary>
        internal static int CallerLanguage(IOrganizationService system, Guid userId)
        {
            if (system == null) throw new ArgumentNullException(nameof(system));
            var q = new QueryExpression("usersettings") { ColumnSet = new ColumnSet("uilanguageid"), TopCount = 1, NoLock = true };
            q.Criteria.AddCondition("systemuserid", ConditionOperator.Equal, userId);
            EntityCollection r = system.RetrieveMultiple(q);
            int? language = r.Entities.Count > 0 ? r.Entities[0].GetAttributeValue<int?>("uilanguageid") : null;
            return language == Spanish ? Spanish : English;
        }

        /// <summary>
        /// "<paramref name="n"/> <paramref name="one"/>" when n is 1, else "n <paramref name="many"/>" (0 takes the
        /// plural, in English and in Spanish). The number is written with the invariant culture.
        /// </summary>
        internal static string Count(int n, string one, string many) =>
            n.ToString(CultureInfo.InvariantCulture) + " " + (n == 1 ? one : many);
    }
}
