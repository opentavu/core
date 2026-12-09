extern alias buffer;

using System;
using Microsoft.Xrm.Sdk;
using OpenTavu.Plugins.Tests.Fakes;
using SummaryText = buffer::OpenTavu.Dataverse.Common.SummaryText;

namespace OpenTavu.Plugins.Tests.Common
{
    /// <summary>The shared summary helper: a count with a noun that agrees with it, and the caller's UI language.</summary>
    public class SummaryTextTests
    {
        private readonly InMemoryOrganizationService _svc = new InMemoryOrganizationService();
        private readonly Guid _user = Guid.NewGuid();

        [Theory]
        [InlineData(0, "0 filas de caché")]
        [InlineData(1, "1 fila de caché")]
        [InlineData(2, "2 filas de caché")]
        [InlineData(1000, "1000 filas de caché")]
        public void Count_uses_the_singular_only_for_one(int n, string expected)
        {
            Assert.Equal(expected, SummaryText.Count(n, "fila de caché", "filas de caché"));
        }

        [Fact]
        public void Count_in_english()
        {
            Assert.Equal("0 leads", SummaryText.Count(0, "lead", "leads"));
            Assert.Equal("1 lead", SummaryText.Count(1, "lead", "leads"));
            Assert.Equal("2 leads", SummaryText.Count(2, "lead", "leads"));
        }

        [Fact]
        public void No_user_settings_row_is_english()
        {
            Assert.Equal(1033, SummaryText.CallerLanguage(_svc, _user));
        }

        [Theory]
        [InlineData(1033, 1033)]
        [InlineData(3082, 3082)]
        [InlineData(0, 1033)]
        [InlineData(1036, 1033)]
        [InlineData(null, 1033)]
        public void The_ui_language_is_spanish_only_when_it_is_3082(int? uiLanguage, int expected)
        {
            var row = new Entity("usersettings") { ["systemuserid"] = _user };
            if (uiLanguage.HasValue) row["uilanguageid"] = uiLanguage.Value;
            _svc.Seed(row);

            Assert.Equal(expected, SummaryText.CallerLanguage(_svc, _user));
        }

        [Fact]
        public void Another_users_setting_does_not_count()
        {
            _svc.Seed(new Entity("usersettings") { ["systemuserid"] = Guid.NewGuid(), ["uilanguageid"] = 3082 });

            Assert.Equal(1033, SummaryText.CallerLanguage(_svc, _user));
        }
    }
}
